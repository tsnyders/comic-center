import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftSoup

/// Sites built on the WordPress MangaThemesia theme. Ported from
/// `lib/core/extensions/sources/mangathemesia_source.dart`; a new site only needs a `Site`.
///
/// Manga and chapter ids are site-relative paths without outer slashes, as on Android:
/// "comics/rebirth-my-vengeance-through-the-mirror", "after-rebirth-…-chapter-1".
public struct MangaThemesiaSource: MangaSource {
    public struct Site: Sendable {
        public var id: String
        public var name: String
        public var baseURL: URL
        public var language: String
        /// Where the catalogue lives ("/manga/" on most sites); manga links sit under it.
        public var cataloguePath: String

        public init(id: String, name: String, baseURL: URL, language: String = "en", cataloguePath: String = "/manga/") {
            self.id = id
            self.name = name
            self.baseURL = baseURL
            self.language = language
            self.cataloguePath = cataloguePath
        }

        public static let thunderScans = Site(
            id: "thunderscans_en", name: "ThunderScans",
            baseURL: URL(string: "https://en-thunderscans.com")!, cataloguePath: "/comics/")
    }

    public let site: Site
    public var id: String { site.id }
    public var name: String { site.name }
    public var baseURL: URL { site.baseURL }
    public var language: String { site.language }
    public var imageHeaders: [String: String] { ["Referer": referer] }

    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    let client: HTTPClient
    var now: @Sendable () -> Date = { Date() }

    /// `clearance` lets a Cloudflare check be passed in the in-app browser.
    public init(site: Site, session: URLSession = .shared, clearance: CloudflareClearance? = nil) {
        self.init(site: site, client: HTTPClient(session: session, userAgent: Self.userAgent, clearance: clearance))
    }

    init(site: Site, client: HTTPClient) {
        self.site = site
        self.client = client
    }

    private var referer: String { baseURL.absoluteString.hasSuffix("/") ? baseURL.absoluteString : baseURL.absoluteString + "/" }
    /// "/comics/" → "comics/", the path the catalogue is fetched from.
    private var catalogue: String { site.cataloguePath.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/" }

    // MARK: Listings

    public func popular(page: Int) async throws -> Page<MangaSummary> {
        try await listing(catalogue, [("page", String(max(page, 1))), ("order", "popular")])
    }

    public func latest(page: Int) async throws -> Page<MangaSummary> {
        try await listing(catalogue, [("page", String(max(page, 1))), ("order", "update")])
    }

    public func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        try await listing("", [("paged", String(max(page, 1))), ("order", "title"), ("s", query)])
    }

    public func genres() async throws -> [GenreOption] {
        let doc = try await fetch(catalogue, [])
        var seen = Set<String>()
        var options: [GenreOption] = []
        for input in doc.all("input[name=genre[]]") {
            guard let value = input.nonEmptyAttr("value"), let inputID = input.nonEmptyAttr("id"),
                  let label = doc.all("label").first(where: { $0.nonEmptyAttr("for") == inputID })?.trimmedText,
                  !label.isEmpty, seen.insert(value).inserted
            else { continue }
            options.append(GenreOption(id: value, name: label))
        }
        return options.sorted { $0.name < $1.name }
    }

    public func byGenre(_ genre: GenreOption, page: Int) async throws -> Page<MangaSummary> {
        try await listing(catalogue, [("page", String(max(page, 1))), ("order", "popular"), ("genre[]", genre.id)])
    }

    private func listing(_ path: String, _ query: [(String, String)]) async throws -> Page<MangaSummary> {
        let doc = try await fetch(path, query)
        return Page(items: cards(doc), hasNextPage: doc.one("a.next.page-numbers, .hpage a.r") != nil)
    }

    /// The `.bsx` cards whose link sits under the catalogue path.
    func cards(_ doc: Document) -> [MangaSummary] {
        let marker = "/" + catalogue
        var seen = Set<String>()
        return doc.all(".bsx").compactMap { card -> MangaSummary? in
            guard let link = card.one("a[href]"), let href = link.nonEmptyAttr("href"), href.contains(marker),
                  let url = HTMLPage.url(href, base: baseURL), let mangaID = Self.pathID(url) else { return nil }
            let title = link.nonEmptyAttr("title") ?? card.one(".tt")?.trimmedText ?? ""
            guard !title.isEmpty, seen.insert(mangaID).inserted else { return nil }
            return MangaSummary(id: mangaID, title: title, coverURL: image(card.one("img")), url: url)
        }
    }

    // MARK: Detail

    public func detail(mangaID: String) async throws -> MangaDetail {
        let doc = try await fetch(try Self.path(mangaID), [])
        func field(_ label: String) -> String? {
            for row in doc.all(".tsinfo .imptdt, .infox .fmed") where row.trimmedText.lowercased().hasPrefix(label) {
                return row.one("i, span")?.trimmedText.nilIfEmpty
            }
            return nil
        }
        var genres: [String] = []
        for genre in doc.all(".mgen a, .seriestugenre a").map(\.trimmedText) where !genre.isEmpty && !genres.contains(genre) {
            genres.append(genre)
        }
        let title = doc.one("h1.entry-title")?.trimmedText ?? ""
        return MangaDetail(
            id: mangaID,
            title: title.isEmpty ? mangaID : title,
            coverURL: image(doc.one(".thumb img")),
            url: HTMLPage.url("/\(mangaID)/", base: baseURL),
            author: field("author"),
            artist: field("artist"),
            description: Self.description(doc),
            genres: genres,
            status: MangaStatus(loose: field("status").map { $0.lowercased() == "complete" ? "completed" : $0 }))
    }

    /// The description block without its scripts, or the `var description = "…"` some sites set instead.
    static func description(_ doc: Document) -> String? {
        if let block = doc.one("[itemprop=description], .entry-content") {
            block.all("script, style").forEach { try? $0.remove() }
            let text = HTMLText.plainText((try? block.html()) ?? "")
            if !text.isEmpty { return text }
        }
        for script in doc.all("script") {
            let source = script.data()
            guard let match = source.firstMatch(of: /\bvar\s+description\s*=\s*("(?:\\.|[^"\\])*")/),
                  let text = try? JSONDecoder().decode(String.self, from: Data(match.1.utf8)), !text.isEmpty
            else { continue }
            return text
        }
        return nil
    }

    // MARK: Chapters

    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let doc = try await fetch(try Self.path(mangaID), [])
        let current = now()
        var seen = Set<String>()
        // Coin-locked chapters have no href and are left out.
        let chapters = doc.all("#chapterlist li").compactMap { row -> ChapterInfo? in
            guard let link = row.one("a[href]"), let href = link.nonEmptyAttr("href"), !href.hasPrefix("#"),
                  let url = HTMLPage.url(href, base: baseURL), let chapterID = Self.pathID(url),
                  seen.insert(chapterID).inserted
            else { return nil }
            let title = row.one(".chapternum")?.trimmedText ?? ""
            return ChapterInfo(
                id: chapterID, title: title.isEmpty ? link.trimmedText : title,
                number: Self.number(title) ?? Self.number(chapterID), language: language,
                uploadDate: row.one(".chapterdate").flatMap { Self.date($0.trimmedText, now: current) }, url: url)
        }
        return chapters.sorted { ($0.number ?? 0) < ($1.number ?? 0) }
    }

    /// "Chapter 12.5" or "…-chapter-12-5" → 12.5.
    static func number(_ text: String) -> Double? {
        guard let match = text.firstMatch(of: /(?i)chapter[\s-]*(\d+(?:[.-]\d+)?)/) else { return nil }
        return Double(match.1.replacingOccurrences(of: "-", with: "."))
    }

    /// "December 18, 2026", "18 December 2026", "3 hours ago" or ISO 8601; calendar dates are UTC.
    static func date(_ text: String, now: Date) -> Date? {
        if let iso = Date.iso8601(text) { return iso }
        if let match = text.firstMatch(of: /(?i)(\d+)\s+(min(?:ute)?|hour|day|week)s?\s+ago/), let count = Double(match.1) {
            let unit: Double = switch match.2.lowercased() {
            case "hour": 3600
            case "day": 86400
            case "week": 604_800
            default: 60
            }
            return now.addingTimeInterval(-count * unit)
        }
        let parts = text.replacingOccurrences(of: ",", with: "").split(whereSeparator: \.isWhitespace).map(String.init)
        guard parts.count == 3, let year = Int(parts[2]) else { return nil }
        let monthAt = Int(parts[0]) == nil ? 0 : 1
        let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
        guard let month = months.firstIndex(where: { parts[monthAt].lowercased().hasPrefix($0) }),
              let day = Int(parts[1 - monthAt]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: month + 1, day: day))
    }

    // MARK: Pages

    public func pageURLs(chapterID: String) async throws -> [URL] {
        let doc = try await fetch(try Self.path(chapterID), [])
        let urls = Self.readerImages(doc).compactMap { HTMLPage.url($0, base: baseURL) }
        if !urls.isEmpty { return urls }
        let rendered = doc.all("#readerarea img").compactMap(image)
        guard !rendered.isEmpty else { throw SourceError.noPages("This \(name) chapter has no pages.") }
        return rendered
    }

    /// The first non-empty image list in the page's `ts_reader.run({…});` call.
    static func readerImages(_ doc: Document) -> [String] {
        for script in doc.all("script") {
            let source = script.data()
            guard let match = source.firstMatch(of: /ts_reader\.run\(\s*(\{.*?\})\s*\)\s*;/.dotMatchesNewlines()),
                  let object = JSON.object(try? JSONSerialization.jsonObject(with: Data(match.1.utf8)))
            else { continue }
            for server in JSON.array(object["sources"]) {
                let images = JSON.array(JSON.object(server)?["images"]).compactMap { $0 as? String }.filter { !$0.isEmpty }
                if !images.isEmpty { return images }
            }
        }
        return []
    }

    // MARK: Helpers

    private func fetch(_ path: String, _ query: [(String, String)]) async throws -> Document {
        var request = URLRequest(url: baseURL.appending(path: path, query: query))
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        return try HTMLPage.parse(try await client.data(for: request), base: baseURL)
    }

    /// Lazy-loaded images keep the real address in data-src or data-lazy-src.
    private func image(_ element: Element?) -> URL? {
        for key in ["data-src", "data-lazy-src", "src"] {
            if let url = HTMLPage.url(element?.nonEmptyAttr(key), base: baseURL) { return url }
        }
        return nil
    }

    /// "https://site/comics/x/" → "comics/x".
    static func pathID(_ url: URL) -> String? {
        let id = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return id.isEmpty ? nil : id
    }

    /// The request path for an id, with a trailing slash as WordPress serves it.
    static func path(_ id: String) throws -> String {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false)
        guard !id.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !id.contains("?"), !id.contains("#")
        else { throw SourceError.invalidID("This id is not a page on the site.") }
        return id + "/"
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
