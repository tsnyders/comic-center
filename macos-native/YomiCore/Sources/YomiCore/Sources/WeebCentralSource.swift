import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftSoup

/// WeebCentral, ported from `lib/core/extensions/sources/weebcentral_source.dart`.
///
/// Series and chapter ids are the site's 26-character ULIDs, as on Android.
public struct WeebCentralSource: MangaSource {
    public let id = "weebcentral_en"
    public let name = "WeebCentral"
    public let baseURL = URL(string: "https://weebcentral.com")!
    public let language = "en"
    /// 18+ in Android's extension catalogue.
    public var isNSFW: Bool { true }
    /// Android sends these on every request, images included.
    public var imageHeaders: [String: String] { ["Referer": referer, "User-Agent": Self.userAgent] }

    /// The browser user agent Android sends to WeebCentral and Flame Comics.
    public static let userAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let pageSize = 32

    let client: HTTPClient

    /// `clearance` lets a Cloudflare check be passed in the in-app browser.
    public init(session: URLSession = .shared, clearance: CloudflareClearance? = nil) {
        self.init(client: HTTPClient(session: session, userAgent: Self.userAgent, clearance: clearance))
    }

    init(client: HTTPClient) {
        self.client = client
    }

    private var referer: String { baseURL.absoluteString + "/" }

    // MARK: Listings

    public func popular(page: Int) async throws -> Page<MangaSummary> {
        try await searchData("", page, sort: "Popularity")
    }

    public func latest(page: Int) async throws -> Page<MangaSummary> {
        try await searchData("", page, sort: "Latest Updates")
    }

    public func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        try await searchData(query, page, sort: "Best Match")
    }

    /// The site gives no page count, so another page is asked for while one has cards.
    private func searchData(_ text: String, _ page: Int, sort: String) async throws -> Page<MangaSummary> {
        let doc = try await document("search/data", [
            ("text", text), ("sort", sort), ("order", "Descending"), ("limit", String(Self.pageSize)),
            ("offset", String(max(page - 1, 0) * Self.pageSize)), ("display_mode", "Full Display"),
        ])
        let items = cards(doc)
        return Page(items: items, hasNextPage: !items.isEmpty)
    }

    func cards(_ doc: Document) -> [MangaSummary] {
        var seen = Set<String>()
        return doc.all("article > section > a[href]").compactMap { link -> MangaSummary? in
            guard let href = link.nonEmptyAttr("href"), let mangaID = Self.ulid(in: href, after: "series"),
                  let image = link.one("img[src*=\"/cover/\"]"), seen.insert(mangaID).inserted
            else { return nil }
            let title = (image.nonEmptyAttr("alt") ?? "").replacing(/\scover$/, with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return MangaSummary(
                id: mangaID, title: title.isEmpty ? mangaID : title,
                coverURL: HTMLPage.url(image.nonEmptyAttr("src"), base: baseURL),
                url: baseURL.appending(path: "series/\(mangaID)", query: []))
        }
    }

    // MARK: Detail

    public func detail(mangaID: String) async throws -> MangaDetail {
        let doc = try await document(try Self.path("series", mangaID), [])
        func field(_ label: String) -> Element? {
            doc.all("li").first { (row: Element) -> Bool in row.one("strong")?.trimmedText.hasPrefix(label) == true }
        }
        func texts(_ element: Element?) -> [String] {
            element?.all("a").map { (link: Element) -> String in link.trimmedText }.filter { !$0.isEmpty } ?? []
        }
        let title = doc.one("h1")?.trimmedText ?? ""
        let authors = texts(field("Author"))
        let description = field("Description")?.one("p")?.trimmedText ?? ""
        let status: MangaStatus = switch field("Status")?.one("a")?.trimmedText.lowercased() ?? "" {
        case "ongoing": .ongoing
        case "complete": .completed
        case "hiatus": .hiatus
        case "canceled": .cancelled
        default: .unknown
        }
        return MangaDetail(
            id: mangaID,
            title: title.isEmpty ? mangaID : title,
            coverURL: HTMLPage.url(doc.one("meta[property=\"og:image\"]")?.nonEmptyAttr("content"), base: baseURL),
            url: baseURL.appending(path: "series/\(mangaID)", query: []),
            author: authors.isEmpty ? nil : authors.joined(separator: ", "),
            artist: nil,
            description: description.isEmpty ? nil : description,
            genres: texts(field("Tags")),
            status: status)
    }

    // MARK: Chapters

    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let doc = try await document(try Self.path("series", mangaID) + "/full-chapter-list", [])
        let chapters = doc.all("div[x-data] > a[href]").compactMap { link -> ChapterInfo? in
            guard let href = link.nonEmptyAttr("href"), let chapterID = Self.ulid(in: href, after: "chapters") else { return nil }
            let title = link.one("span.flex > span")?.trimmedText ?? ""
            let number = title.firstMatch(of: /(?i)(?:Chapter|Volume)\s+(\d+(?:\.\d+)?)/).flatMap { Double($0.1) }
            return ChapterInfo(
                id: chapterID, title: title.isEmpty ? "Chapter" : title, number: number,
                volume: title.hasPrefix("Volume") ? number : nil, language: language,
                uploadDate: link.one("time[datetime]")?.nonEmptyAttr("datetime").flatMap { Date.iso8601($0) },
                url: baseURL.appending(path: "chapters/\(chapterID)", query: []))
        }
        return chapters.sorted { ($0.number ?? 0) < ($1.number ?? 0) }
    }

    // MARK: Pages

    public func pageURLs(chapterID: String) async throws -> [URL] {
        let doc = try await document(
            try Self.path("chapters", chapterID) + "/images", [("is_prev", "False"), ("reading_style", "long_strip")])
        let urls = doc.all("section[x-data*=\"scroll\"] > img[src]").compactMap { (image: Element) -> URL? in
            HTMLPage.url(image.nonEmptyAttr("src"), base: baseURL)
        }
        guard !urls.isEmpty else { throw SourceError.noPages("WeebCentral has no readable pages for this chapter.") }
        return urls
    }

    // MARK: Helpers

    /// The ULID after "/<prefix>/" in a link, as Android's `_id` reads it.
    static func ulid(in href: String, after prefix: String) -> String? {
        guard let match = href.firstMatch(of: /\/([a-z]+)\/([A-Z0-9]{26})(?:\/|$)/), match.1 == prefix else { return nil }
        return String(match.2)
    }

    /// "<prefix>/<ULID>" for a well-formed id only.
    static func path(_ prefix: String, _ id: String) throws -> String {
        guard id.wholeMatch(of: /[A-Z0-9]{26}/) != nil else {
            throw SourceError.invalidID("This id is not a \(prefix == "series" ? "title" : "chapter") on WeebCentral.")
        }
        return prefix + "/" + id
    }

    private func document(_ path: String, _ query: [(String, String)]) async throws -> Document {
        var request = URLRequest(url: baseURL.appending(path: path, query: query))
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        return try HTMLPage.parse(try await client.data(for: request), base: baseURL)
    }
}
