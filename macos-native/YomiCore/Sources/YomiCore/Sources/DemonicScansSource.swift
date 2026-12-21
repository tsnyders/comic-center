import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftSoup

/// Demonic Scans, scraped from its HTML pages (it has no API). Ported from
/// `lib/core/extensions/sources/demonicscans_source.dart`.
///
/// Manga ids are the decoded URL slug ("Pick-Me-Up"). Chapter ids are
/// `chaptered.php?manga=11699&chapter=232`, or Android's legacy `{slug}/{chapter-slug}`.
public struct DemonicScansSource: MangaSource {
    public let id = "demonicscans_en"
    public let name = "DemonicScans"
    public let baseURL = URL(string: "https://demonicscans.org")!
    public let language = "en"
    public var imageHeaders: [String: String] { ["Referer": "https://demonicscans.org/"] }

    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"

    let client: HTTPClient

    /// `clearance` lets a Cloudflare check be passed in the in-app browser.
    public init(session: URLSession = .shared, clearance: CloudflareClearance? = nil) {
        self.init(client: HTTPClient(session: session, userAgent: Self.userAgent, clearance: clearance))
    }

    init(client: HTTPClient) {
        self.client = client
    }

    // MARK: Listings

    public func popular(page: Int) async throws -> Page<MangaSummary> {
        let doc = try await fetch("advanced.php", [("list", String(max(page, 1))), ("status", "all"), ("orderby", "VIEWS DESC")])
        let items = doc.all("div#advanced-content > div.advanced-element").compactMap { card -> MangaSummary? in
            guard let link = card.one("a[href]") else { return nil }
            let title = card.one("h1").map { $0.ownText().trimmingCharacters(in: .whitespacesAndNewlines) }
            return summary(href: link.nonEmptyAttr("href"), title: title ?? link.trimmedText, cover: card.one("img"))
        }
        return Page(items: items, hasNextPage: Self.hasNext(doc))
    }

    public func latest(page: Int) async throws -> Page<MangaSummary> {
        let doc = try await fetch("lastupdates.php", [("list", String(max(page, 1)))])
        // Ads come as update cards with a .toffee-badge.
        let items = doc.all("div#updates-container > div.updates-element").compactMap { card -> MangaSummary? in
            guard card.one(".toffee-badge") == nil,
                  let link = card.one("div.updates-element-info a[href*=/manga/]") ?? card.one("div.thumb a[href*=/manga/]")
            else { return nil }
            return summary(href: link.nonEmptyAttr("href"), title: link.trimmedText, cover: card.one("div.thumb img"))
        }
        return Page(items: items, hasNextPage: Self.hasNext(doc))
    }

    public func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        // One page of results; the site has no paging for search.
        guard page <= 1 else { return Page(items: [], hasNextPage: false) }
        let doc = try await fetch("search.php", [("manga", query)])
        // The site's class really is "seach-right".
        let items = doc.all("body > a[href]").compactMap { link in
            summary(href: link.nonEmptyAttr("href"), title: link.one("div.seach-right > div")?.trimmedText, cover: link.one("img"))
        }
        return Page(items: items, hasNextPage: false)
    }

    private func summary(href: String?, title: String?, cover: Element?) -> MangaSummary? {
        guard let slug = href.flatMap(Self.slug), !slug.isEmpty else { return nil }
        let title = title.flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown"
        return MangaSummary(
            id: slug, title: title, coverURL: HTMLPage.url(cover?.nonEmptyAttr("src"), base: baseURL),
            url: mangaURL(slug))
    }

    /// The pager shows a "Next" link while there are more pages.
    static func hasNext(_ doc: Document) -> Bool {
        doc.all("div.pagination a").contains { $0.trimmedText == "Next" }
    }

    // MARK: Detail

    public func detail(mangaID: String) async throws -> MangaDetail {
        let doc = try await fetch(mangaPath(mangaID), [])
        let cover = doc.one("div#manga-page img") ?? doc.one("img.border-box") ?? doc.one("img[src*=/thumbnails/]")
        var genres: [String] = []
        for genre in doc.all("div.genres-list > li").map(\.trimmedText) where !genre.isEmpty && !genres.contains(genre) {
            genres.append(genre)
        }
        let stats = doc.one("div#manga-info-stats")
        return MangaDetail(
            id: mangaID,
            title: doc.one("h1.big-fat-titles")?.trimmedText ?? mangaID,
            coverURL: HTMLPage.url(cover?.nonEmptyAttr("src"), base: baseURL),
            url: mangaURL(mangaID),
            // The site writes "updating" when it has no author.
            author: Self.stat(stats, "Author").flatMap { $0.lowercased() == "updating" ? nil : $0 },
            description: doc.one("div#manga-info-rightColumn > div > div.white-font")?.trimmedText,
            genres: genres,
            status: MangaStatus(loose: Self.stat(stats, "Status")))
    }

    /// A value from the stats block: rows of `<li>label</li><li>value</li>`.
    static func stat(_ stats: Element?, _ label: String) -> String? {
        for row in stats?.all("div") ?? [] {
            let items = row.all("li")
            guard let first = items.first, first.trimmedText.lowercased().contains(label.lowercased()) else { continue }
            return items.count > 1 ? items[1].trimmedText : nil
        }
        return nil
    }

    // MARK: Chapters

    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let doc = try await fetch(mangaPath(mangaID), [])
        // Newest first on the page; ascending here.
        return doc.all("div#chapters-list a.chplinks").reversed().compactMap { link -> ChapterInfo? in
            guard let href = link.nonEmptyAttr("href"), let chapterID = Self.chapterID(href) else { return nil }
            let name = link.ownText().trimmingCharacters(in: .whitespacesAndNewlines)
            let number = href.firstMatch(of: /chapter=(\d+)/).flatMap { Double($0.1) }
                ?? name.firstMatch(of: /(?i)(?:chapter\s+)?(\d+(?:\.\d+)?)/).flatMap { Double($0.1) }
            return ChapterInfo(
                id: chapterID, title: name.isEmpty ? "Chapter" : name, number: number, language: "en",
                uploadDate: link.one("span").flatMap { Date.iso8601($0.trimmedText) },
                url: HTMLPage.url("/" + chapterID, base: baseURL))
        }
    }

    // MARK: Pages

    public func pageURLs(chapterID: String) async throws -> [URL] {
        let doc: Document
        if chapterID.hasPrefix("chaptered.php?") {
            // The site redirects to /title/{slug}/chapter/{n}/{id}; URLSession follows it.
            guard let components = URLComponents(string: chapterID), let query = components.queryItems,
                  !query.isEmpty, query.allSatisfy({ $0.value?.allSatisfy(\.isNumber) == true })
            else { throw SourceError.invalidID("DemonicScans chapter ID is invalid.") }
            doc = try await fetch("chaptered.php", query.map { ($0.name, $0.value ?? "") })
        } else {
            let parts = chapterID.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }) else {
                throw SourceError.invalidID("DemonicScans chapter ID is invalid.")
            }
            doc = try await fetch("manga/\(parts[0])/\(parts[1])", [])
        }
        let urls = doc.all("img.imgholder").compactMap { HTMLPage.url($0.nonEmptyAttr("src"), base: baseURL) }
        guard !urls.isEmpty else { throw SourceError.noPages("This DemonicScans chapter has no pages.") }
        return urls
    }

    // MARK: Helpers

    private func fetch(_ path: String, _ query: [(String, String)]) async throws -> Document {
        var request = URLRequest(url: baseURL.appending(path: path, query: query))
        request.setValue("https://demonicscans.org/", forHTTPHeaderField: "Referer")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        return try HTMLPage.parse(try await client.data(for: request), base: baseURL)
    }

    private func mangaPath(_ mangaID: String) -> String { "manga/\(mangaID)" }
    private func mangaURL(_ slug: String) -> URL { baseURL.appendingPathComponent(mangaPath(slug)) }

    /// "/manga/Murim%2DLogin?x" → "Murim-Login".
    static func slug(_ href: String) -> String? {
        let path = href.split(separator: "#").first.map(String.init) ?? href
        let parts = (path.split(separator: "?").first.map(String.init) ?? path).split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(of: "manga"), index + 1 < parts.count else { return nil }
        let slug = HTMLPage.fullyDecoded(parts[index + 1])
        return slug.contains("/") ? nil : slug
    }

    /// "/chaptered.php?manga=1&chapter=2" → "chaptered.php?manga=1&chapter=2";
    /// "/manga/{slug}/{chapter}" → "{slug}/{chapter}", decoded.
    static func chapterID(_ href: String) -> String? {
        let cleaned = href.split(separator: "#").first.map(String.init) ?? href
        if let range = cleaned.range(of: "chaptered.php") {
            return String(cleaned[range.lowerBound...])
        }
        let path = cleaned.split(separator: "?").first.map(String.init) ?? cleaned
        let parts = path.split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(of: "manga"), index + 2 < parts.count else { return nil }
        return "\(HTMLPage.fullyDecoded(parts[index + 1]))/\(HTMLPage.fullyDecoded(parts[index + 2]))"
    }
}
