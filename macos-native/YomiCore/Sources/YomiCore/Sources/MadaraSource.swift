import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftSoup

/// Sites built on the WordPress Madara theme. Ported from
/// `lib/core/extensions/sources/madara_source.dart`; a new site only needs a `Site`.
///
/// Manga and chapter ids are site-relative paths without outer slashes, as on Android:
/// "manga/martial-peak", "manga/martial-peak/chapter-3862".
public struct MadaraSource: MangaSource {
    public struct Site: Sendable {
        public var id: String
        public var name: String
        public var baseURL: URL
        public var language: String
        public var isNSFW: Bool
        /// Where the catalogue lives ("/manga/" on most sites).
        public var cataloguePath: String
        /// The prefix of the site's genre links.
        public var genrePath: String

        public init(
            id: String, name: String, baseURL: URL, language: String = "en", isNSFW: Bool = false,
            cataloguePath: String = "/manga/", genrePath: String = "/manga-genre/"
        ) {
            self.id = id
            self.name = name
            self.baseURL = baseURL
            self.language = language
            self.isNSFW = isNSFW
            self.cataloguePath = cataloguePath
            self.genrePath = genrePath
        }

        // Ids, URLs and 18+ flags as in Android's ExtensionFactory.
        public static let manhuaPlus = Site(id: "manhuaplus_en", name: "ManhuaPlus", baseURL: URL(string: "https://manhuaplus.com")!)
        public static let manhwaTop = Site(
            id: "manhwatop_en", name: "ManhwaTop", baseURL: URL(string: "https://manhwatop.com")!, isNSFW: true)
        public static let toonily = Site(
            id: "toonily_en", name: "Toonily", baseURL: URL(string: "https://toonily.com")!, isNSFW: true,
            cataloguePath: "/serie/", genrePath: "/genre/")
    }

    public let site: Site
    public var id: String { site.id }
    public var name: String { site.name }
    public var baseURL: URL { site.baseURL }
    public var language: String { site.language }
    public var isNSFW: Bool { site.isNSFW }
    public var imageHeaders: [String: String] { ["Referer": referer] }

    let client: HTTPClient
    var now: @Sendable () -> Date = { Date() }

    /// `clearance` lets a Cloudflare check be passed in the in-app browser.
    public init(site: Site, session: URLSession = .shared, clearance: CloudflareClearance? = nil) {
        self.init(site: site, client: HTTPClient(session: session, userAgent: MangaThemesiaSource.userAgent, clearance: clearance))
    }

    init(site: Site, client: HTTPClient) {
        self.site = site
        self.client = client
    }

    private var referer: String { baseURL.absoluteString.hasSuffix("/") ? baseURL.absoluteString : baseURL.absoluteString + "/" }

    // MARK: Listings

    public func popular(page: Int) async throws -> Page<MangaSummary> {
        try await listing(Self.paged(site.cataloguePath, page), [("m_orderby", "views")])
    }

    public func latest(page: Int) async throws -> Page<MangaSummary> {
        try await listing(Self.paged(site.cataloguePath, page), [("m_orderby", "latest")])
    }

    public func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        try await listing(Self.paged("/", page), [("s", query), ("post_type", "wp-manga")])
    }

    /// The genre links on the catalogue page; the id is the link's path, as on Android.
    public func genres() async throws -> [GenreOption] {
        let doc = try await fetch(Self.paged(site.cataloguePath, 1), [])
        var seen = Set<String>()
        var options: [GenreOption] = []
        for link in doc.all("a[href]") {
            guard let url = HTMLPage.url(link.nonEmptyAttr("href"), base: baseURL), url.host == baseURL.host else { continue }
            let path = url.path.hasSuffix("/") ? url.path : url.path + "/"
            guard path.hasPrefix(site.genrePath), path != site.genrePath else { continue }
            let label = link.trimmedText
                .replacing(/\s*\(\d+\)\s*$/, with: "")
                .replacing(/^Top\s+/, with: "")
            guard !label.isEmpty, seen.insert(path).inserted else { continue }
            options.append(GenreOption(id: path, name: label))
        }
        return options.sorted { $0.name < $1.name }
    }

    public func byGenre(_ genre: GenreOption, page: Int) async throws -> Page<MangaSummary> {
        try await listing(Self.paged(genre.id, page), [("m_orderby", "views")])
    }

    private func listing(_ path: String, _ query: [(String, String)]) async throws -> Page<MangaSummary> {
        let doc = try await fetch(path, query)
        return Page(items: cards(doc), hasNextPage: doc.one("a.nextpostslink, .nav-previous a") != nil)
    }

    /// Catalogue cards (.page-item-detail) and search rows (.c-tabs-item__content).
    func cards(_ doc: Document) -> [MangaSummary] {
        var seen = Set<String>()
        return doc.all(".page-item-detail, .c-tabs-item__content").compactMap { card -> MangaSummary? in
            guard let link = card.one(".post-title a, .post-title h3 a, h3 a, h4 a, h5 a"),
                  let url = HTMLPage.url(link.nonEmptyAttr("href"), base: baseURL),
                  let mangaID = MangaThemesiaSource.pathID(url), !link.trimmedText.isEmpty,
                  seen.insert(mangaID).inserted
            else { return nil }
            return MangaSummary(id: mangaID, title: link.trimmedText, coverURL: image(card.one("img")), url: url)
        }
    }

    /// "/manga/", 3 → "manga/page/3/"; page 1 is the path itself.
    static func paged(_ path: String, _ page: Int) -> String {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let base = trimmed.isEmpty ? "" : trimmed + "/"
        return page > 1 ? base + "page/\(page)/" : base
    }

    // MARK: Detail

    public func detail(mangaID: String) async throws -> MangaDetail {
        let doc = try await fetch(try MangaThemesiaSource.path(mangaID), [])
        let heading = doc.one(".post-title h1, h1")
        heading?.all(".manga-title-badges").forEach { try? $0.remove() }
        var status = ""
        for row in doc.all(".post-content_item") where row.one(".summary-heading")?.trimmedText.lowercased() == "status" {
            status = row.one(".summary-content")?.trimmedText.lowercased() ?? ""
        }
        var genres: [String] = []
        for genre in doc.all(".genres-content a").map({ (link: Element) -> String in link.trimmedText })
        where !genre.isEmpty && !genres.contains(genre) {
            genres.append(genre)
        }
        let title = heading?.trimmedText ?? ""
        let description = doc.one(".summary__content").map { HTMLText.plainText((try? $0.html()) ?? "") }
        return MangaDetail(
            id: mangaID,
            title: title.isEmpty ? mangaID : title,
            coverURL: image(doc.one(".summary_image img")),
            url: HTMLPage.url("/\(mangaID)/", base: baseURL),
            author: doc.one(".author-content")?.trimmedText.nilIfEmpty,
            artist: doc.one(".artist-content")?.trimmedText.nilIfEmpty,
            description: description?.nilIfEmpty,
            genres: genres,
            status: MangaStatus(loose: status == "complete" ? "completed" : status == "on hold" ? "hiatus" : status))
    }

    // MARK: Chapters

    /// The chapters on the title page, else from either of the two POST endpoints Madara defers them to.
    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        var doc = try await fetch(try MangaThemesiaSource.path(mangaID), [])
        if doc.one(".wp-manga-chapter") == nil {
            let postID = doc.one("#manga-chapters-holder")?.nonEmptyAttr("data-id")
                ?? doc.one(".rating-post-id")?.nonEmptyAttr("value")
            do {
                doc = try await post(try MangaThemesiaSource.path(mangaID) + "ajax/chapters/", form: nil)
            } catch {
                // A blocked endpoint must not look like an empty chapter list.
                if postID == nil || error is CancellationError { throw error }
            }
            if doc.one(".wp-manga-chapter") == nil, let postID {
                doc = try await post("wp-admin/admin-ajax.php", form: [("action", "manga_get_chapters"), ("manga", postID)])
            }
        }
        let current = now()
        var seen = Set<String>()
        let chapters = doc.all(".wp-manga-chapter").compactMap { row -> ChapterInfo? in
            guard let link = row.one("a[href]"), let href = link.nonEmptyAttr("href"), !href.hasPrefix("#"),
                  let url = HTMLPage.url(href, base: baseURL), let chapterID = MangaThemesiaSource.pathID(url),
                  seen.insert(chapterID).inserted
            else { return nil }
            let title = link.trimmedText
            let date = row.one(".chapter-release-date")
            let dateText = date?.one("[title]")?.nonEmptyAttr("title") ?? date?.trimmedText ?? ""
            return ChapterInfo(
                id: chapterID, title: title, number: Self.number(title) ?? Self.number(chapterID), language: language,
                uploadDate: MangaThemesiaSource.date(dateText, now: current), url: url)
        }
        return chapters.sorted { ($0.number ?? 0) < ($1.number ?? 0) }
    }

    /// "Chapter 12.5", "Ch. 7" or "…-chapter-12-5" → 12.5.
    static func number(_ text: String) -> Double? {
        guard let match = text.firstMatch(of: /(?i)(?:chapter|ch\.?)[\s-]*(\d+(?:[.-]\d+)?)/) else { return nil }
        return Double(match.1.replacingOccurrences(of: "-", with: "."))
    }

    // MARK: Pages

    public func pageURLs(chapterID: String) async throws -> [URL] {
        let doc = try await fetch(try MangaThemesiaSource.path(chapterID), [])
        let urls = doc.all(".reading-content img").compactMap(image)
        guard !urls.isEmpty else { throw SourceError.noPages("\(name) has no readable pages for this chapter.") }
        return urls
    }

    // MARK: Helpers

    private func fetch(_ path: String, _ query: [(String, String)]) async throws -> Document {
        var request = URLRequest(url: baseURL.appending(path: path, query: query))
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        return try HTMLPage.parse(try await client.data(for: request), base: baseURL)
    }

    /// A POST answered with HTML; `form` is sent url-encoded.
    private func post(_ path: String, form: [(String, String)]?) async throws -> Document {
        var request = URLRequest(url: baseURL.appending(path: path, query: []))
        request.httpMethod = "POST"
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        if let form {
            var components = URLComponents()
            components.queryItems = form.map { (pair: (String, String)) -> URLQueryItem in URLQueryItem(name: pair.0, value: pair.1) }
            request.httpBody = Data((components.percentEncodedQuery ?? "").utf8)
            request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        }
        return try HTMLPage.parse(try await client.data(for: request), base: baseURL)
    }

    /// Lazy-loaded images keep the real address in data-src or data-lazy-src.
    private func image(_ element: Element?) -> URL? {
        for key in ["data-src", "data-lazy-src", "src"] {
            if let url = HTMLPage.url(element?.nonEmptyAttr(key), base: baseURL) { return url }
        }
        return nil
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
