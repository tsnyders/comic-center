import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftSoup

/// MangaTaro, from its WordPress JSON catalogue and reader endpoints. Ported from
/// `lib/core/extensions/sources/mangataro_source.dart`.
///
/// Manga ids are URL slugs ("blame"); chapter ids are the numeric ids the reader uses.
public struct MangaTaroSource: MangaSource {
    public let id = "mangataro_en"
    public let name = "MangaTaro"
    public let baseURL = URL(string: "https://mangataro.org")!
    public let language = "en"
    public var imageHeaders: [String: String] { ["Referer": "https://mangataro.org/"] }

    static let userAgent = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
    /// Genres with fewer titles are mostly one-off tags; Browse lists the rest.
    static let minimumGenreTitles = 20

    let client: HTTPClient
    /// The time signed into the chapter-list token; fixed in tests.
    var now: @Sendable () -> Date = { Date() }

    public init(session: URLSession = .shared, clearance: CloudflareClearance? = nil) {
        self.init(client: HTTPClient(session: session, userAgent: Self.userAgent, clearance: clearance))
    }

    init(client: HTTPClient) {
        self.client = client
    }

    // MARK: Listings

    public func popular(page: Int) async throws -> Page<MangaSummary> {
        // Android reads /wp-json/manga/v1/popular, which now returns a single title.
        try await catalogue(page: page, sort: "popular_desc")
    }

    public func latest(page: Int) async throws -> Page<MangaSummary> {
        let body = JSON.object(try await client.json(for: post("wp-json/manga/v1/latest-chapters", ["page": max(page, 1)])))
        let items = summaries(JSON.array(body?["data"]))
        return Page(items: items, hasNextPage: (body?["has_more"] as? Bool) ?? !items.isEmpty)
    }

    public func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        try await catalogue(page: page, sort: "post_desc", search: query)
    }

    public func genres() async throws -> [GenreOption] {
        let doc = try await document("browse", referer: nil)
        var genres: [String: GenreOption] = [:]
        for button in doc.all("#genre-list button.genre-btn[data-value]") {
            guard let id = button.nonEmptyAttr("data-value"),
                  let name = button.one("div").map({ $0.ownText().trimmingCharacters(in: .whitespacesAndNewlines) }),
                  !name.isEmpty, !name.hasPrefix("["),
                  let count = button.children().last().flatMap({ Int($0.trimmedText) }),
                  count >= Self.minimumGenreTitles
            else { continue }
            genres[id] = GenreOption(id: id, name: name)
        }
        return genres.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func byGenre(_ genreID: String, page: Int) async throws -> Page<MangaSummary> {
        try await catalogue(page: page, sort: "post_desc", genres: [genreID])
    }

    /// The browse page's catalogue. Its sort values carry a direction ("popular_desc");
    /// without one the site falls back to the newest posts.
    private func catalogue(page: Int, sort: String, search: String = "", genres: [String] = []) async throws -> Page<MangaSummary> {
        let genresJSON = String(decoding: try JSONSerialization.data(withJSONObject: genres), as: UTF8.self)
        let request = try post("wp-json/manga/v1/load", [
            "page": max(page, 1), "search": search, "years": "[]", "genres": genresJSON, "types": "[]",
            "statuses": "[]", "sort": sort, "genreMatchMode": "any",
        ])
        let items = summaries(JSON.array(try await client.json(for: request)))
        return Page(items: items, hasNextPage: !items.isEmpty)
    }

    private func summaries(_ values: [Any]) -> [MangaSummary] {
        var seen: Set<String> = []
        return values.compactMap { value -> MangaSummary? in
            guard let item = JSON.object(value) else { return nil }
            let link = JSON.string(item["manga_permalink"]) ?? JSON.string(item["permalink"]) ?? JSON.string(item["url"])
            guard let slug = JSON.string(item["slug"]) ?? link.flatMap(Self.slug), seen.insert(slug).inserted else {
                return nil
            }
            return MangaSummary(
                id: slug, title: JSON.string(item["title"]).map(HTMLText.plainText) ?? Self.humanize(slug),
                coverURL: JSON.url(item["cover"]) ?? JSON.url(item["thumbnail"]), url: mangaURL(slug))
        }
    }

    // MARK: Detail

    public func detail(mangaID: String) async throws -> MangaDetail {
        let doc = try await document(try mangaPath(mangaID), referer: nil)
        let schema = Self.comicSeries(doc)
        let author: String? = switch schema["author"] {
        case let one as [String: Any]: JSON.string(one["name"])
        case let many as [Any]:
            many.compactMap { JSON.object($0).flatMap { JSON.string($0["name"]) } ?? JSON.string($0) }
                .joined(separator: ", ")
        default: nil
        }
        var genres: [String] = []
        for tag in doc.all("a[href*=/tag/]").map(\.trimmedText) where !tag.isEmpty && !genres.contains(tag) {
            genres.append(tag)
        }
        let description = (try? doc.one("#description-content-tab")?.html()).map(HTMLText.plainText)
            ?? JSON.string(schema["description"]).map(HTMLText.plainText)
        return MangaDetail(
            id: mangaID,
            title: doc.one("h1")?.trimmedText ?? JSON.string(schema["name"]) ?? Self.humanize(mangaID),
            coverURL: HTMLPage.url(doc.one(".manga-page-wrapper img")?.nonEmptyAttr("src"), base: baseURL)
                ?? JSON.url(schema["image"]),
            url: mangaURL(mangaID),
            author: author?.isEmpty == true ? nil : author,
            description: description?.isEmpty == true ? nil : description,
            genres: genres,
            status: MangaStatus(loose: JSON.string(schema["status"])))
    }

    /// The page's schema.org ComicSeries block, or an empty object.
    static func comicSeries(_ doc: Document) -> [String: Any] {
        for script in doc.all("script[type=application/ld+json]") {
            guard let data = script.data().data(using: .utf8),
                  let value = JSON.object(try? JSONSerialization.jsonObject(with: data)),
                  JSON.string(value["@type"]) == "ComicSeries"
            else { continue }
            return value
        }
        return [:]
    }

    // MARK: Chapters

    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let path = try mangaPath(mangaID)
        let doc = try await document(path, referer: nil)
        guard let numericID = doc.one(".chapter-list[data-manga-id]")?.nonEmptyAttr("data-manga-id"),
              numericID.allSatisfy(\.isNumber)
        else { throw SourceError.invalidResponse("MangaTaro could not identify this title.") }

        let (token, timestamp) = Self.token(at: now())
        var request = URLRequest(url: baseURL.appending(path: "auth/manga-chapters", query: [
            ("manga_id", numericID), ("offset", "0"), ("limit", "500"), ("order", "DESC"),
            ("_t", token), ("_ts", String(timestamp)),
        ]))
        request.setValue(baseURL.appendingPathComponent(path).absoluteString, forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let body = JSON.object(try await client.json(for: request)), body["success"] as? Bool == true else {
            throw SourceError.invalidResponse("MangaTaro could not load chapters for this title.")
        }
        let chapters = JSON.array(body["chapters"]).compactMap { value -> ChapterInfo? in
            guard let chapter = JSON.object(value), let id = JSON.string(chapter["id"]) else { return nil }
            let number = JSON.double(chapter["chapter"])
            let base = number.map { "Chapter \(Self.format($0))" } ?? "Chapter"
            let subtitle = JSON.string(chapter["title"]).map(HTMLText.plainText) ?? ""
            return ChapterInfo(
                id: id, title: subtitle.isEmpty ? base : "\(base) - \(subtitle)", number: number,
                scanlator: JSON.string(chapter["group_name"]), language: JSON.string(chapter["language"]) ?? "en",
                url: JSON.url(chapter["url"]))
        }
        return chapters.sorted { ($0.number ?? 0) < ($1.number ?? 0) }
    }

    /// The chapter list's anti-scraping token: the first 16 hex digits of
    /// md5("{unix seconds}mng_ch_{yyyyMMddHH in UTC}").
    static func token(at date: Date) -> (token: String, timestamp: Int) {
        let timestamp = Int(date.timeIntervalSince1970)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        let hour = String(format: "%04d%02d%02d%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0)
        let digest = Insecure.MD5.hash(data: Data("\(timestamp)mng_ch_\(hour)".utf8))
        return (digest.map { String(format: "%02x", $0) }.joined().prefix(16).description, timestamp)
    }

    // MARK: Pages

    public func pageURLs(chapterID: String) async throws -> [URL] {
        guard !chapterID.isEmpty, chapterID.allSatisfy(\.isASCII), chapterID.allSatisfy(\.isNumber) else {
            throw SourceError.invalidID("MangaTaro chapter ID is invalid.")
        }
        var request = URLRequest(url: baseURL.appending(path: "auth/chapter-content", query: [("chapter_id", chapterID)]))
        request.setValue("https://mangataro.org/", forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let body = JSON.object(try await client.json(for: request)), body["success"] as? Bool == true else {
            throw SourceError.invalidResponse("MangaTaro could not load this chapter.")
        }
        let urls = JSON.array(body["images"]).compactMap(JSON.url)
        guard !urls.isEmpty else { throw SourceError.noPages("MangaTaro returned no pages for this chapter.") }
        return urls
    }

    // MARK: Helpers

    private func post(_ path: String, _ body: [String: Any]) throws -> URLRequest {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://mangataro.org/", forHTTPHeaderField: "Referer")
        return request
    }

    private func document(_ path: String, referer: String?) async throws -> Document {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.setValue(referer ?? "https://mangataro.org/", forHTTPHeaderField: "Referer")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        return try HTMLPage.parse(try await client.data(for: request), base: baseURL)
    }

    private func mangaPath(_ mangaID: String) throws -> String {
        guard !mangaID.isEmpty, !mangaID.contains("/"), mangaID != ".", mangaID != ".." else {
            throw SourceError.invalidID("MangaTaro manga ID is invalid.")
        }
        return "manga/\(mangaID)"
    }

    private func mangaURL(_ slug: String) -> URL { baseURL.appendingPathComponent("manga/\(slug)") }

    /// "https://mangataro.org/manga/blame/" → "blame".
    static func slug(_ link: String) -> String? {
        let parts = (URL(string: link)?.path ?? link).split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(of: "manga"), index + 1 < parts.count else { return nil }
        return parts[index + 1].removingPercentEncoding ?? parts[index + 1]
    }

    static func humanize(_ slug: String) -> String {
        slug.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    static func format(_ number: Double) -> String {
        number.rounded() == number ? String(Int(number)) : String(number)
    }
}
