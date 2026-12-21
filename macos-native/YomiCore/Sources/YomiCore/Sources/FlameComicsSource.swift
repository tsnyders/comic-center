import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftSoup

/// Flame Comics, ported from `lib/core/extensions/sources/flamecomics_source.dart`. Every page
/// is a Next.js page, so everything is read from its `__NEXT_DATA__` props.
///
/// Series ids are the site's numbers ("165"); chapter ids are "<series>/<token>", as on Android.
public struct FlameComicsSource: MangaSource {
    public let id = "flamecomics_en"
    public let name = "Flame Comics"
    public let baseURL = URL(string: "https://flamecomics.xyz")!
    public let language = "en"
    /// Android sends these on every request, images included.
    public var imageHeaders: [String: String] { ["Referer": referer, "User-Agent": WeebCentralSource.userAgent] }

    static let cdn = "https://cdn.flamecomics.xyz/uploads/images/series"
    static let pageSize = 20
    /// What Dart's `Uri.encodeComponent` leaves as is.
    static let componentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

    let client: HTTPClient

    /// `clearance` lets a Cloudflare check be passed in the in-app browser.
    public init(session: URLSession = .shared, clearance: CloudflareClearance? = nil) {
        self.init(client: HTTPClient(session: session, userAgent: WeebCentralSource.userAgent, clearance: clearance))
    }

    init(client: HTTPClient) {
        self.client = client
    }

    private var referer: String { baseURL.absoluteString + "/" }

    // MARK: Listings

    public func popular(page: Int) async throws -> Page<MangaSummary> {
        try await browse("", page)
    }

    public func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        try await browse(query.trimmingCharacters(in: .whitespacesAndNewlines), page)
    }

    /// The browse page lists every series at once; it is filtered and paged here, as on Android.
    private func browse(_ query: String, _ page: Int) async throws -> Page<MangaSummary> {
        let needle = query.lowercased()
        let series = JSON.array(try await props("browse")["series"]).compactMap(JSON.object).filter { (item: [String: Any]) -> Bool in
            guard item["series_id"] != nil else { return false }
            let titles = [JSON.string(item["title"]) ?? ""] + Self.strings(item["altTitles"])
            return needle.isEmpty || titles.contains { (title: String) -> Bool in title.lowercased().contains(needle) }
        }
        let ranked = series.sorted { (a: [String: Any], b: [String: Any]) -> Bool in
            (JSON.double(a["popularityRank"]) ?? .infinity) < (JSON.double(b["popularityRank"]) ?? .infinity)
        }
        return Self.page(ranked.compactMap(summary), page)
    }

    /// The home page's finite update feed, paged here as on Android.
    public func latest(page: Int) async throws -> Page<MangaSummary> {
        var seen = Set<String>()
        var items: [MangaSummary] = []
        for block in JSON.array(JSON.object(try await props("")["latestEntries"])?["blocks"]) {
            for value in JSON.array(JSON.object(block)?["series"]) {
                if let item = JSON.object(value), let summary = summary(item), seen.insert(summary.id).inserted {
                    items.append(summary)
                }
            }
        }
        return Self.page(items, page)
    }

    static func page(_ items: [MangaSummary], _ page: Int) -> Page<MangaSummary> {
        let start = max(page - 1, 0) * pageSize
        guard start < items.count else { return Page(items: [], hasNextPage: false) }
        let end = min(start + pageSize, items.count)
        return Page(items: Array(items[start..<end]), hasNextPage: end < items.count)
    }

    func summary(_ item: [String: Any]) -> MangaSummary? {
        guard let seriesID = JSON.string(item["series_id"]) else { return nil }
        return MangaSummary(
            id: seriesID, title: JSON.string(item["title"]) ?? seriesID, coverURL: cover(item),
            url: baseURL.appending(path: "series/\(seriesID)", query: []))
    }

    /// "<cdn>/<series>/<cover>?<last_edit>"; the query busts the CDN cache when the cover changes.
    func cover(_ item: [String: Any]) -> URL? {
        guard let seriesID = JSON.string(item["series_id"]), let file = JSON.string(item["cover"]),
              let name = file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return nil }
        let edit = JSON.string(item["last_edit"]).map { "?" + $0 } ?? ""
        return URL(string: "\(Self.cdn)/\(seriesID)/\(name)\(edit)")
    }

    // MARK: Detail

    public func detail(mangaID: String) async throws -> MangaDetail {
        let series = JSON.object(try await props(try Self.path(series: mangaID))["series"]) ?? [:]
        let authors = Self.strings(series["author"])
        let artists = Self.strings(series["artist"])
        let description = JSON.string(series["description"]).map(HTMLText.plainText) ?? ""
        let tags = Self.strings(series["tags"])
        let status: MangaStatus = switch JSON.string(series["status"])?.lowercased() ?? "" {
        case "ongoing": .ongoing
        case "completed": .completed
        case "hiatus": .hiatus
        case "dropped": .cancelled
        default: .unknown
        }
        return MangaDetail(
            id: mangaID,
            title: JSON.string(series["title"]) ?? mangaID,
            coverURL: cover(series),
            url: baseURL.appending(path: "series/\(mangaID)", query: []),
            author: authors.isEmpty ? nil : authors.joined(separator: ", "),
            artist: artists.isEmpty ? nil : artists.joined(separator: ", "),
            description: description.isEmpty ? nil : description,
            genres: series["tags"] != nil ? tags : Self.strings(series["categories"]),
            status: status)
    }

    // MARK: Chapters

    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let rows = JSON.array(try await props(try Self.path(series: mangaID))["chapters"])
        let chapters = rows.compactMap { (value: Any) -> ChapterInfo? in
            guard let row = JSON.object(value), let token = JSON.string(row["token"]) else { return nil }
            let chapterID = "\(mangaID)/\(token)"
            let number = JSON.string(row["chapter"]) ?? ""
            let title = JSON.string(row["title"]).map { " - " + $0 } ?? ""
            return ChapterInfo(
                id: chapterID, title: "Chapter \(number)\(title)", number: JSON.double(row["chapter"]),
                language: language,
                uploadDate: JSON.double(row["release_date"]).map { Date(timeIntervalSince1970: $0) },
                url: baseURL.appending(path: "series/\(chapterID)", query: []))
        }
        return chapters.sorted { ($0.number ?? 0) < ($1.number ?? 0) }
    }

    // MARK: Pages

    /// `images` is either an object keyed "0", "1", … or a list; each needs a file name.
    public func pageURLs(chapterID: String) async throws -> [URL] {
        let chapter = JSON.object(try await props(try Self.path(chapter: chapterID))["chapter"]) ?? [:]
        let images: [Any] = if let keyed = JSON.object(chapter["images"]) {
            keyed.keys.sorted { (a: String, b: String) -> Bool in (Int(a) ?? .max) < (Int(b) ?? .max) }
                .compactMap { (key: String) -> Any? in keyed[key] }
        } else {
            JSON.array(chapter["images"])
        }
        let release = JSON.string(chapter["release_date"]).map { "?" + $0 } ?? ""
        let urls = images.compactMap { (value: Any) -> URL? in
            guard let name = JSON.object(value)?["name"] as? String,
                  let encoded = name.addingPercentEncoding(withAllowedCharacters: Self.componentAllowed)
            else { return nil }
            return URL(string: "\(Self.cdn)/\(chapterID)/\(encoded)\(release)")
        }
        guard !urls.isEmpty else { throw SourceError.noPages("Flame Comics has no readable pages for this chapter.") }
        return urls
    }

    // MARK: Helpers

    static func strings(_ value: Any?) -> [String] {
        JSON.array(value).compactMap { $0 as? String }.filter { !$0.isEmpty }
    }

    /// "series/<number>" for a numeric id only.
    static func path(series id: String) throws -> String {
        guard id.wholeMatch(of: /[0-9]+/) != nil else { throw SourceError.invalidID("This id is not a title on Flame Comics.") }
        return "series/" + id
    }

    /// "series/<number>/<token>" for a chapter id only.
    static func path(chapter id: String) throws -> String {
        guard id.wholeMatch(of: /[0-9]+\/[A-Za-z0-9]+/) != nil else {
            throw SourceError.invalidID("This id is not a chapter on Flame Comics.")
        }
        return "series/" + id
    }

    /// The page's `props.pageProps`.
    private func props(_ path: String) async throws -> [String: Any] {
        var request = URLRequest(url: path.isEmpty ? baseURL : baseURL.appending(path: path, query: []))
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        let doc = try HTMLPage.parse(try await client.data(for: request), base: baseURL)
        guard let raw = doc.one("#__NEXT_DATA__")?.data(), !raw.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: Data(raw.utf8)),
              let pageProps = JSON.object(JSON.object(JSON.object(root)?["props"])?["pageProps"])
        else { throw SourceError.invalidResponse("Flame Comics could not load this page.") }
        return pageProps
    }
}
