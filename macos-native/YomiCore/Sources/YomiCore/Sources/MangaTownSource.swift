import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftSoup

/// MangaTown (www.mangatown.com), the site behind Tachiyomi's "MangaTown" extension.
///
/// Manga ids are slugs ("berserk"); chapter ids are "<slug>/c386" or "<slug>/v01/c001", the site path
/// without "/manga/" and the trailing slash. The reader shows one image per page view, so every
/// page view of a chapter is loaded to find its images.
public struct MangaTownSource: MangaSource {
    public var id: String { "mangatown_en" }
    public var name: String { "MangaTown" }
    public var baseURL: URL { URL(string: "https://www.mangatown.com")! }
    public var language: String { "en" }
    /// The image hosts answer 403 without the site's Referer.
    public var imageHeaders: [String: String] { ["Referer": referer, "User-Agent": WeebCentralSource.userAgent] }

    let client: HTTPClient

    /// `clearance` lets a Cloudflare check be passed in the in-app browser, should the site add one.
    public init(session: URLSession = .shared, clearance: CloudflareClearance? = nil) {
        self.init(client: HTTPClient(session: session, userAgent: WeebCentralSource.userAgent, clearance: clearance))
    }

    init(client: HTTPClient) {
        self.client = client
    }

    private var referer: String { baseURL.absoluteString + "/" }

    // MARK: Listings

    public func popular(page: Int) async throws -> Page<MangaSummary> {
        try await listing(page <= 1 ? "/hot/" : "/hot/\(page).htm")
    }

    public func latest(page: Int) async throws -> Page<MangaSummary> {
        try await listing(page <= 1 ? "/latest/" : "/latest/\(page).htm")
    }

    public func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return try await listing("/search?name=\(name)&page=\(max(page, 1))")
    }

    /// The pager's "next" link is `javascript:void(0)` on the last page.
    private func listing(_ path: String) async throws -> Page<MangaSummary> {
        let doc = try await document(path)
        let next = doc.one(".next-page a.next")?.nonEmptyAttr("href")
        let items = cards(doc)
        return Page(items: items, hasNextPage: !items.isEmpty && HTMLPage.url(next, base: baseURL) != nil)
    }

    func cards(_ doc: Document) -> [MangaSummary] {
        var seen = Set<String>()
        return doc.all("ul.manga_pic_list li").compactMap { (card: Element) -> MangaSummary? in
            guard let link = card.one("a.manga_cover[href]"), let url = HTMLPage.url(link.nonEmptyAttr("href"), base: baseURL),
                  let slug = Self.slug(url), seen.insert(slug).inserted
            else { return nil }
            // Search cuts long names to "..." in the text; the title attribute has them whole.
            let title = link.nonEmptyAttr("title") ?? card.one(".title a")?.trimmedText ?? ""
            return MangaSummary(id: slug, title: title.isEmpty ? slug : title, coverURL: image(card.one("img")), url: url)
        }
    }

    // MARK: Detail

    public func detail(mangaID: String) async throws -> MangaDetail {
        let path = try Self.path(manga: mangaID)
        let doc = try await document(path)
        let rows = doc.all(".detail_info ul li")
        func field(_ label: String) -> Element? {
            rows.first { (row: Element) -> Bool in row.one("b")?.trimmedText.lowercased().hasPrefix(label) == true }
        }
        func links(_ label: String) -> [String] {
            field(label)?.all("a").map { (link: Element) -> String in link.trimmedText }.filter { !$0.isEmpty } ?? []
        }
        // The full summary ends with a "HIDE" link; the other span is cut short.
        let summary = doc.one(".detail_info span#show") ?? doc.one(".detail_info span#hide")
        summary?.all("a").forEach { (link: Element) in _ = try? link.remove() }
        let description = summary.map { (element: Element) -> String in HTMLText.plainText((try? element.html()) ?? "") }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let status = field("status")?.ownText().lowercased() ?? ""
        let title = doc.one("h1.title-top")?.trimmedText ?? ""
        let authors = links("author")
        let artists = links("artist")
        return MangaDetail(
            id: mangaID,
            title: title.isEmpty ? mangaID : title,
            coverURL: image(doc.one(".detail_info img")),
            url: URL(string: baseURL.absoluteString + path),
            author: authors.isEmpty ? nil : authors.joined(separator: ", "),
            artist: artists.isEmpty ? nil : artists.joined(separator: ", "),
            description: description.isEmpty ? nil : description,
            genres: links("demographic") + links("genre"),
            status: MangaStatus(loose: status.contains("ongoing") ? "ongoing" : status.contains("completed") ? "completed" : ""))
    }

    // MARK: Chapters

    /// The title page lists every chapter, newest first; they are returned oldest first.
    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let doc = try await document(try Self.path(manga: mangaID))
        var seen = Set<String>()
        let chapters = doc.all("ul.chapter_list li").compactMap { (row: Element) -> ChapterInfo? in
            guard let link = row.one("a[href]"), let url = HTMLPage.url(link.nonEmptyAttr("href"), base: baseURL),
                  let match = url.path.wholeMatch(of: #/^/manga/([A-Za-z0-9_-]+)/(?:(v[0-9A-Za-z.]+)/)?c([0-9.]+)/?/#),
                  match.1 == mangaID
            else { return nil }
            let chapterID = "\(match.1)/" + (match.2.map { "\($0)/" } ?? "") + "c\(match.3)"
            guard seen.insert(chapterID).inserted else { return nil }
            // An extra <span> beside the link holds the chapter's own name, if it has one.
            let name = row.all("span").first { (span: Element) -> Bool in !span.hasAttr("class") }?.trimmedText ?? ""
            let text = link.trimmedText
            let title = [text.isEmpty ? "Chapter \(match.3)" : text, name].filter { !$0.isEmpty }.joined(separator: ": ")
            return ChapterInfo(
                id: chapterID, title: title, number: Double(match.3),
                volume: match.2.flatMap { Double($0.dropFirst()) }, language: language,
                uploadDate: Self.date(row.one("span.time")?.trimmedText), url: URL(string: baseURL.absoluteString + "/manga/\(chapterID)/"))
        }
        return chapters.reversed()
    }

    /// "Jul 10,2026", or "Today Dec 21,2026" for recent chapters.
    static func date(_ text: String?) -> Date? {
        guard let text, let match = text.firstMatch(of: /[A-Z][a-z]{2} [0-9]{1,2},[0-9]{4}/) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "MMM d,yyyy"
        return formatter.date(from: String(match.0))
    }

    // MARK: Pages

    /// Page 1 lists every page view in its page picker ("…/c386/", "…/c386/2.html", then a
    /// "featured.html" page that is not part of the chapter); each view holds one `img#image`.
    public func pageURLs(chapterID: String) async throws -> [URL] {
        let chapterPath = try Self.path(chapter: chapterID)
        let first = try await document(chapterPath)
        // Paths are compared without the trailing slash, which URL.path drops on some platforms.
        let chapterBase = String(chapterPath.dropLast())
        var views: [String] = []
        for option in first.all(".page_select select option") {
            guard let value = option.nonEmptyAttr("value"), let url = HTMLPage.url(value, base: baseURL),
                  url.host == baseURL.host
            else { continue }
            let path = url.path.hasSuffix("/") ? String(url.path.dropLast()) : url.path
            guard path != chapterBase, path.hasPrefix(chapterBase + "/"),
                  path.dropFirst(chapterBase.count + 1).wholeMatch(of: /[0-9]+\.html/) != nil, !views.contains(path)
            else { continue }
            views.append(path)
        }
        let firstImage = image(first.one("img#image"))
        let rest = try await withThrowingTaskGroup(of: (Int, URL?).self) { group -> [URL?] in
            for index in views.indices {
                let path = views[index]
                group.addTask { (index, image(try await document(path).one("img#image"))) }
            }
            var found = [URL?](repeating: nil, count: views.count)
            for try await (index, url) in group { found[index] = url }
            return found
        }
        let urls = [firstImage] + rest
        guard urls.allSatisfy({ $0 != nil }) else {
            throw SourceError.noPages("\(name) has no readable pages for this chapter.")
        }
        return urls.compactMap { $0 }
    }

    // MARK: Helpers

    /// The slug of a "/manga/<slug>/" link.
    private static func slug(_ url: URL) -> String? {
        url.path.wholeMatch(of: #/^/manga/([A-Za-z0-9_-]+)/?/#).map { String($0.1) }
    }

    /// "/manga/<slug>/" for a plain slug.
    static func path(manga id: String) throws -> String {
        guard id.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil else {
            throw SourceError.invalidID("This id is not a title on MangaTown.")
        }
        return "/manga/\(id)/"
    }

    /// "/manga/<slug>/c386/" for "<slug>/c386" or "<slug>/v01/c001".
    static func path(chapter id: String) throws -> String {
        guard id.wholeMatch(of: /[A-Za-z0-9_-]+\/(?:v[0-9A-Za-z.]+\/)?c[0-9.]+/) != nil else {
            throw SourceError.invalidID("This id is not a chapter on MangaTown.")
        }
        return "/manga/\(id)/"
    }

    private func document(_ path: String) async throws -> Document {
        guard let url = URL(string: baseURL.absoluteString + path) else {
            throw SourceError.invalidID("This id is not on MangaTown.")
        }
        var request = URLRequest(url: url)
        request.setValue(referer, forHTTPHeaderField: "Referer")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        return try HTMLPage.parse(try await client.data(for: request), base: baseURL)
    }

    /// Covers are linked over http; the same hosts serve https, which App Transport Security allows.
    private func image(_ element: Element?) -> URL? {
        guard let url = HTMLPage.url(element?.nonEmptyAttr("src"), base: baseURL) else { return nil }
        guard url.scheme == "http", var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.scheme = "https"
        return parts.url ?? url
    }
}
