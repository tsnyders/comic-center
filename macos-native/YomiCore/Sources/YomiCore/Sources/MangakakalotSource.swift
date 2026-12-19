import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftSoup

/// The MangaBox layout shared by Mangakakalot and NatoManga. Ported from
/// `lib/core/extensions/sources/mangakakalot_source.dart`; a new site only needs a `Site`.
///
/// Manga ids are slugs ("martial-peak"); chapter ids are "manga/<slug>/<chapter-slug>", as on Android.
public struct MangakakalotSource: MangaSource {
    public struct Site: Sendable {
        public var id: String
        public var name: String
        public var baseURL: URL
        public var isNSFW: Bool

        public init(id: String, name: String, baseURL: URL, isNSFW: Bool) {
            self.id = id
            self.name = name
            self.baseURL = baseURL
            self.isNSFW = isNSFW
        }

        // Ids and URLs as in Android's ExtensionFactory.create(); both are 18+ in its catalogue.
        public static let mangakakalot = Site(
            id: "mangakakalot_en", name: "Mangakakalot", baseURL: URL(string: "https://www.mangakakalot.gg")!, isNSFW: true)
        public static let natoManga = Site(
            id: "natomanga_en", name: "NatoManga", baseURL: URL(string: "https://www.natomanga.com")!, isNSFW: true)
    }

    public let site: Site
    public var id: String { site.id }
    public var name: String { site.name }
    public var baseURL: URL { site.baseURL }
    public var language: String { "en" }
    public var isNSFW: Bool { site.isNSFW }
    /// The image CDN refuses pages and covers without the site's Referer. The clearance adds the
    /// cookie and browser user agent for hosts it has passed, as Android's cookie header does.
    public var imageHeaders: [String: String] { ["Referer": referer, "User-Agent": MangaThemesiaSource.userAgent] }

    let client: HTTPClient

    /// `clearance` lets a Cloudflare check be passed in the in-app browser.
    public init(site: Site, session: URLSession = .shared, clearance: CloudflareClearance? = nil) {
        self.init(site: site, client: HTTPClient(session: session, userAgent: MangaThemesiaSource.userAgent, clearance: clearance))
    }

    init(site: Site, client: HTTPClient) {
        self.site = site
        self.client = client
    }

    private var referer: String { baseURL.absoluteString + "/" }

    // MARK: Listings

    public func popular(page: Int) async throws -> Page<MangaSummary> {
        try await listing("manga-list/hot-manga", page)
    }

    public func latest(page: Int) async throws -> Page<MangaSummary> {
        try await listing("manga-list/latest-manga", page)
    }

    public func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        try await listing("search/story/" + Self.searchSlug(query), page)
    }

    /// "One  Piece" → "One_Piece", as the site's search form sends it.
    static func searchSlug(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacing(/[\s\/]+/, with: "_")
    }

    /// The sites give no reliable page count, so another page is asked for while one has cards.
    private func listing(_ path: String, _ page: Int) async throws -> Page<MangaSummary> {
        let items = cards(try await document(path, [("page", String(page))]))
        return Page(items: items, hasNextPage: !items.isEmpty)
    }

    func cards(_ doc: Document) -> [MangaSummary] {
        var seen = Set<String>()
        return doc.all(".list-truyen-item-wrap, .list-comic-item-wrap, .story_item, .itemupdate").compactMap { card -> MangaSummary? in
            guard let link = card.one("h3 a[href]"), let url = HTMLPage.url(link.nonEmptyAttr("href"), base: baseURL)
            else { return nil }
            let parts = url.path.split(separator: "/").map(String.init)
            guard parts.count == 2, parts[0] == "manga", seen.insert(parts[1]).inserted else { return nil }
            let title = link.trimmedText
            return MangaSummary(id: parts[1], title: title.isEmpty ? parts[1] : title, coverURL: image(card.one("img")), url: url)
        }
    }

    // MARK: Detail

    public func detail(mangaID: String) async throws -> MangaDetail {
        let doc = try await document(try Self.path(manga: mangaID), [])
        let info = doc.one(".manga-info-top, .panel-story-info")
        func field(_ label: String) -> Element? {
            info?.all("li, tr").first { (row: Element) -> Bool in row.trimmedText.lowercased().hasPrefix(label) }
        }
        let title = info?.one("h1, h2")?.trimmedText ?? ""
        let status = field("status")?.trimmedText.lowercased() ?? ""
        let authors = field("author")?.all("a").map { (link: Element) -> String in link.trimmedText }.filter { !$0.isEmpty } ?? []
        let description = doc.one("#noidungm, #panel-story-info-description, #contentBox")
            .map { (element: Element) -> String in HTMLText.plainText((try? element.html()) ?? "") } ?? ""
        return MangaDetail(
            id: mangaID,
            title: title.isEmpty ? mangaID : title,
            coverURL: image(doc.one(".manga-info-pic img, .info-image img")),
            url: baseURL.appending(path: "manga/\(mangaID)", query: []),
            author: authors.isEmpty ? nil : authors.joined(separator: ", "),
            artist: nil,
            description: description.isEmpty ? nil : description,
            genres: field("genre")?.all("a").map { (link: Element) -> String in link.trimmedText }.filter { !$0.isEmpty } ?? [],
            status: MangaStatus(loose: status.contains("ongoing") ? "ongoing" : status.contains("completed") ? "completed" : ""))
    }

    // MARK: Chapters

    /// The chapter list comes from the sites' JSON API, not the title page.
    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        var request = URLRequest(url: baseURL.appending(
            path: "api/" + (try Self.path(manga: mangaID)) + "/chapters", query: [("limit", "-1")]))
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let root = JSON.object(try await client.json(for: request))
        guard let root, root["success"] as? Bool == true, let rows = JSON.object(root["data"])?["chapters"] as? [Any] else {
            throw SourceError.invalidResponse("\(name) could not load the chapter list.")
        }
        let chapters = rows.compactMap { (value: Any) -> ChapterInfo? in
            guard let row = JSON.object(value), let slug = row["chapter_slug"] as? String, !slug.isEmpty else { return nil }
            let chapterID = "manga/\(mangaID)/\(slug)"
            return ChapterInfo(
                id: chapterID, title: JSON.string(row["chapter_name"]) ?? "Chapter",
                number: JSON.double(row["chapter_num"]), language: language,
                uploadDate: JSON.date(row["updated_at"]), url: baseURL.appending(path: chapterID, query: []))
        }
        return chapters.sorted { ($0.number ?? 0) < ($1.number ?? 0) }
    }

    // MARK: Pages

    /// The reader script's `cdns` and `chapterImages` arrays, else the reader's images.
    public func pageURLs(chapterID: String) async throws -> [URL] {
        let doc = try await document(try Self.path(chapter: chapterID), [])
        for script in doc.all("script") {
            let text = script.data()
            let cdns = Self.strings(text.firstMatch(of: /(?s)cdns\s*=\s*(\[.*?\])/)?.1)
            let images = Self.strings(text.firstMatch(of: /(?s)chapterImages\s*=\s*(\[.*?\])/)?.1)
            if let cdn = cdns.first, !images.isEmpty, let base = URL(string: cdn.hasSuffix("/") ? cdn : cdn + "/") {
                let urls = images.compactMap { (path: String) -> URL? in
                    HTMLPage.url(path.hasPrefix("/") ? String(path.dropFirst()) : path, base: base)
                }
                if !urls.isEmpty { return urls }
            }
        }
        let urls = doc.all(".container-chapter-reader > img").compactMap(image)
        guard !urls.isEmpty else { throw SourceError.noPages("\(name) has no readable pages for this chapter.") }
        return urls
    }

    private static func strings(_ array: Substring?) -> [String] {
        guard let array, let value = try? JSONSerialization.jsonObject(with: Data(array.utf8)) as? [Any] else { return [] }
        return value.compactMap { $0 as? String }
    }

    // MARK: Helpers

    /// "manga/<slug>" for a slug without slashes.
    static func path(manga id: String) throws -> String {
        guard !id.isEmpty, !id.contains("/"), id != ".", id != "..", !id.contains("?"), !id.contains("#") else {
            throw SourceError.invalidID("This id is not a title on the site.")
        }
        return "manga/" + id
    }

    /// "manga/<slug>/<chapter>" only.
    static func path(chapter id: String) throws -> String {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "manga", parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !id.contains("?"), !id.contains("#")
        else { throw SourceError.invalidID("This id is not a chapter on the site.") }
        return id
    }

    private func document(_ path: String, _ query: [(String, String)]) async throws -> Document {
        var request = URLRequest(url: baseURL.appending(path: path, query: query))
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        return try HTMLPage.parse(try await client.data(for: request), base: baseURL)
    }

    private func image(_ element: Element?) -> URL? {
        HTMLPage.url(element?.nonEmptyAttr("data-src"), base: baseURL) ?? HTMLPage.url(element?.nonEmptyAttr("src"), base: baseURL)
    }
}
