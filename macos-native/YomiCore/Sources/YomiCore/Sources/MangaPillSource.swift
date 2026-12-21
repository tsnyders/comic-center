import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftSoup

/// MangaPill, scraped from its HTML pages. Ported from
/// `lib/core/extensions/sources/mangapill_source.dart`.
///
/// Manga ids are `{number}/{slug}` ("7529/kagurabachi"); chapter ids are the chapter path
/// without its leading slash ("chapters/7529-10001000/kagurabachi-chapter-1").
public struct MangaPillSource: MangaSource {
    public let id = "mangapill_en"
    public let name = "MangaPill"
    public let baseURL = URL(string: "https://mangapill.com")!
    public let language = "en"
    /// Its image CDN answers 403 without this Referer, covers included.
    public var imageHeaders: [String: String] { ["Referer": "https://mangapill.com/"] }

    static let userAgent = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"

    let client: HTTPClient

    public init(session: URLSession = .shared, clearance: CloudflareClearance? = nil) {
        self.init(client: HTTPClient(session: session, userAgent: Self.userAgent, clearance: clearance))
    }

    init(client: HTTPClient) {
        self.client = client
    }

    // MARK: Listings

    public func popular(page: Int) async throws -> Page<MangaSummary> {
        // The home page's trending titles. Android read /search?page=N for later pages,
        // which the site now leaves empty without a query, so there is one page.
        guard page <= 1 else { return Page(items: [], hasNextPage: false) }
        return Page(items: cards(try await document("", [])), hasNextPage: false)
    }

    public func latest(page: Int) async throws -> Page<MangaSummary> {
        let items = cards(try await document("chapters", [("page", String(max(page, 1)))]))
        return Page(items: items, hasNextPage: !items.isEmpty)
    }

    public func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        let items = cards(try await document("search", [("q", query), ("page", String(max(page, 1)))]))
        return Page(items: items, hasNextPage: !items.isEmpty)
    }

    public func genres() async throws -> [GenreOption] {
        let doc = try await document("search", [])
        var genres: [String: GenreOption] = [:]
        for input in doc.all("input[name=genre][value]") {
            guard let id = input.nonEmptyAttr("value"),
                  let name = input.parent().map({ $0.ownText().trimmingCharacters(in: .whitespacesAndNewlines) }),
                  !name.isEmpty
            else { continue }
            genres[id] = GenreOption(id: id, name: name)
        }
        return genres.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func byGenre(_ genreID: String, page: Int) async throws -> Page<MangaSummary> {
        let items = cards(try await document("search", [("genre", genreID), ("page", String(max(page, 1)))]))
        return Page(items: items, hasNextPage: !items.isEmpty)
    }

    /// Every title card on a page: links to /manga/{n}/{slug}, with the nearest image as cover.
    func cards(_ doc: Document) -> [MangaSummary] {
        var order: [String] = []
        var found: [String: MangaSummary] = [:]
        for link in doc.all("a[href^=/manga/]") {
            guard let href = link.nonEmptyAttr("href")?.split(separator: "?").first.map(String.init),
                  let match = href.wholeMatch(of: /\/manga\/(\d+\/[^\/]+)\/?/)
            else { continue }
            let mangaID = String(match.1)
            var container: Element? = link
            for _ in 0..<3 where container?.one("img") == nil {
                container = container?.parent()
            }
            // Card links hold the title in their first div; a second one has alternative names.
            var title = (link.one("div") ?? link).trimmedText
            if title.isEmpty {
                title = container?.all("a[href=\(href)]").map(\.trimmedText).first { !$0.isEmpty } ?? ""
            }
            let existing = found[mangaID]
            if existing == nil { order.append(mangaID) }
            found[mangaID] = MangaSummary(
                id: mangaID,
                title: title.isEmpty ? existing?.title ?? Self.humanize(mangaID) : title,
                coverURL: Self.imageURL(container?.one("img") ?? link.one("img"), base: baseURL) ?? existing?.coverURL,
                url: HTMLPage.url(href, base: baseURL))
        }
        return order.compactMap { found[$0] }
    }

    // MARK: Detail

    public func detail(mangaID: String) async throws -> MangaDetail {
        let doc = try await document(try mangaPath(mangaID), [])
        let title = doc.one("h1")?.trimmedText ?? Self.humanize(mangaID)
        let cover = doc.all("img").first { (try? $0.attr("alt")) == title }
        let description = (try? doc.one("h1")?.parent()?.parent()?.one("p.text--secondary")?.html())
            .map(HTMLText.plainText)
        var genres: [String] = []
        for genre in doc.all("a[href^=/search?genre=]").map(\.trimmedText) where !genre.isEmpty && !genres.contains(genre) {
            genres.append(genre)
        }
        let status = doc.all("label").first { $0.trimmedText.lowercased() == "status" }
            .flatMap { try? $0.nextElementSibling()?.text() }
        return MangaDetail(
            id: mangaID,
            title: title,
            coverURL: Self.imageURL(cover, base: baseURL)
                ?? HTMLPage.url(doc.one("meta[property=og:image]")?.nonEmptyAttr("content"), base: baseURL),
            url: baseURL.appendingPathComponent("manga/\(mangaID)"),
            description: description?.isEmpty == true ? nil : description,
            genres: genres,
            status: Self.status(status))
    }

    static func status(_ text: String?) -> MangaStatus {
        switch text?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "on hiatus": .hiatus
        case "discontinued": .cancelled
        case let other: MangaStatus(loose: other)
        }
    }

    // MARK: Chapters

    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let doc = try await document(try mangaPath(mangaID), [])
        var seen: Set<String> = []
        let chapters = doc.all("a[href^=/chapters/]").compactMap { link -> ChapterInfo? in
            guard let href = link.nonEmptyAttr("href")?.trimmingCharacters(in: .whitespaces) else { return nil }
            let chapterID = String(href.dropFirst())
            guard seen.insert(chapterID).inserted else { return nil }
            let titleAttr = (try? link.attr("title")) ?? ""
            let text = link.trimmedText.isEmpty ? (titleAttr.isEmpty ? "Chapter" : titleAttr) : link.trimmedText
            let number = "\(text) \(titleAttr)".firstMatch(of: /(?i)chapter\s+(\d+(?:\.\d+)?)/).flatMap { Double($0.1) }
            return ChapterInfo(
                id: chapterID, title: number.map { "Chapter \(Self.format($0))" } ?? text, number: number,
                language: "en", url: HTMLPage.url(href, base: baseURL))
        }
        return chapters.sorted { ($0.number ?? 0) < ($1.number ?? 0) }
    }

    // MARK: Pages

    public func pageURLs(chapterID: String) async throws -> [URL] {
        let path = chapterID.hasPrefix("/") ? String(chapterID.dropFirst()) : chapterID
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.first == "chapters", parts.count >= 2, parts.dropFirst().allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." })
        else { throw SourceError.invalidID("MangaPill chapter ID is invalid.") }
        let doc = try await document(path, [])
        let urls = doc.all("img.js-page").compactMap { Self.imageURL($0, base: baseURL) }
        guard !urls.isEmpty else { throw SourceError.noPages("MangaPill returned no pages for this chapter.") }
        return urls
    }

    // MARK: Helpers

    private func document(_ path: String, _ query: [(String, String)]) async throws -> Document {
        let url = path.isEmpty ? baseURL.appendingPathComponent("/") : baseURL.appending(path: path, query: query)
        var request = URLRequest(url: url)
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        return try HTMLPage.parse(try await client.data(for: request), base: baseURL)
    }

    private func mangaPath(_ mangaID: String) throws -> String {
        guard mangaID.wholeMatch(of: /\d+\/[^\/]+/) != nil, !mangaID.hasSuffix("/..") else {
            throw SourceError.invalidID("MangaPill manga ID is invalid.")
        }
        return "manga/\(mangaID)"
    }

    /// Images load lazily from `data-src`.
    static func imageURL(_ image: Element?, base: URL) -> URL? {
        HTMLPage.url(image?.nonEmptyAttr("data-src") ?? image?.nonEmptyAttr("src"), base: base)
    }

    static func humanize(_ mangaID: String) -> String {
        (mangaID.split(separator: "/").last ?? "").split(separator: "-")
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    static func format(_ number: Double) -> String {
        number.rounded() == number ? String(Int(number)) : String(number)
    }
}
