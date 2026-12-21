import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SwiftSoup

/// WEBTOON, ported from `lib/core/extensions/sources/webtoons_source.dart`.
///
/// Manga ids are "webtoon/<titleNo>" or "canvas/<titleNo>"; chapter ids are the viewer link
/// without its leading slash ("en/…/episode-1/viewer?title_no=…&episode_no=1"), as on Android.
public struct WebtoonsSource: MangaSource {
    public let id = "webtoons_en"
    public let name = "WEBTOON"
    public let baseURL = URL(string: "https://www.webtoons.com")!
    public let language = "en"
    /// The image CDN answers 403 without this Referer. Android sends these on every request.
    public var imageHeaders: [String: String] {
        ["Referer": "https://www.webtoons.com", "User-Agent": WeebCentralSource.userAgent]
    }

    static let pageSize = 20
    static let episodesAPI = URL(string: "https://m.webtoons.com/api/v1")!

    let client: HTTPClient

    /// `clearance` lets a Cloudflare check be passed in the in-app browser.
    public init(session: URLSession = .shared, clearance: CloudflareClearance? = nil) {
        self.init(client: HTTPClient(session: session, userAgent: WeebCentralSource.userAgent, clearance: clearance))
    }

    init(client: HTTPClient) {
        self.client = client
    }

    // MARK: Listings

    /// The ranking is one finite list, so it is paged here and page one is never repeated.
    public func popular(page: Int) async throws -> Page<MangaSummary> {
        FlameComicsSource.page(cards(try await document(baseURL.appending(path: "en/ranking/popular", query: []))), page)
    }

    /// Today's originals, most recently updated first, paged here as on Android.
    public func latest(page: Int) async throws -> Page<MangaSummary> {
        let url = baseURL.appending(path: "en/originals/" + Self.weekday(Date()), query: [("sortOrder", "UPDATE")])
        return FlameComicsSource.page(cards(try await document(url)), page)
    }

    /// Pages past the last answer with no cards.
    public func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        let url = baseURL.appending(path: "en/search/originals", query: [("keyword", query), ("page", String(page))])
        let items = cards(try await document(url))
        return Page(items: items, hasNextPage: !items.isEmpty)
    }

    /// "monday" … "sunday" for the local day, as Dart's `DateTime.now().weekday` gives it.
    static func weekday(_ date: Date, calendar: Calendar = .current) -> String {
        let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        return days[(calendar.component(.weekday, from: date) - 1) % 7]
    }

    func cards(_ doc: Document) -> [MangaSummary] {
        var seen = Set<String>()
        return doc.all(".webtoon_list li a[href]").compactMap { link -> MangaSummary? in
            guard let url = HTMLPage.url(link.nonEmptyAttr("href"), base: baseURL), let mangaID = Self.mangaID(url),
                  let title = link.one(".title, .subj")?.trimmedText, !title.isEmpty, seen.insert(mangaID).inserted
            else { return nil }
            let image = link.one("img")
            let cover = HTMLPage.url(image?.nonEmptyAttr("data-src"), base: baseURL)
                ?? HTMLPage.url(image?.nonEmptyAttr("src"), base: baseURL)
            return MangaSummary(id: mangaID, title: title, coverURL: cover, url: url)
        }
    }

    /// "webtoon/<n>" or, for Canvas (challenge) series, "canvas/<n>", from a series link.
    static func mangaID(_ url: URL) -> String? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let number = items.first(where: { $0.name == "title_no" || $0.name == "titleNo" })?.value,
              number.wholeMatch(of: /[0-9]+/) != nil
        else { return nil }
        let canvas = url.path.contains("/canvas/") || url.path.hasPrefix("/challenge/")
        return (canvas ? "canvas/" : "webtoon/") + number
    }

    // MARK: Detail

    /// The desktop episode list resolves a title number to the series page.
    public func detail(mangaID: String) async throws -> MangaDetail {
        let (kind, number) = try Self.parts(mangaID)
        let url = baseURL.appending(path: (kind == "canvas" ? "challenge/" : "") + "episodeList", query: [("titleNo", number)])
        let doc = try await document(url)
        let title = doc.one("h1.subj, h3.subj")?.trimmedText ?? ""
        let schedule = doc.one("#_asideDetail .day_info")?.trimmedText.lowercased() ?? ""
        let header = doc.one(".detail_header .author_area, .detail_header .author")
        // The author area also holds an "author info" button; its links are the names.
        let names = header?.all("a").map { (link: Element) -> String in link.trimmedText }.filter { !$0.isEmpty } ?? []
        let author = names.isEmpty ? (header?.trimmedText ?? "") : names.joined(separator: ", ")
        let description = doc.one("#_asideDetail .summary")?.trimmedText ?? ""
        var genres: [String] = []
        for genre in doc.all(".detail_header .genre").map({ (element: Element) -> String in element.trimmedText })
        where !genre.isEmpty && !genres.contains(genre) {
            genres.append(genre)
        }
        return MangaDetail(
            id: mangaID,
            title: title.isEmpty ? mangaID : title,
            coverURL: HTMLPage.url(doc.one("meta[property=\"og:image\"]")?.nonEmptyAttr("content"), base: baseURL),
            url: url,
            author: author.isEmpty ? nil : author,
            artist: nil,
            description: description.isEmpty ? nil : description,
            genres: genres,
            status: schedule.contains("completed") ? .completed : schedule.isEmpty ? .unknown : .ongoing)
    }

    // MARK: Chapters

    /// Episodes come from the mobile site's JSON; paid and app-only episodes are not listed.
    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let (kind, _) = try Self.parts(mangaID)
        var query = [("pageSize", "99999")]
        if kind == "canvas" { query.append(("readingLanguageCode", "en")) }
        let request = request(Self.episodesAPI.appending(path: mangaID + "/episodes", query: query), accept: "application/json")
        let result = JSON.object(JSON.object(try await client.json(for: request))?["result"])
        guard let episodes = result?["episodeList"] as? [Any] else {
            throw SourceError.invalidResponse("WEBTOON could not load the episode list.")
        }
        let chapters = episodes.compactMap { (value: Any) -> ChapterInfo? in
            guard let episode = JSON.object(value), let link = episode["viewerLink"] as? String,
                  let components = URLComponents(string: link), let query = components.percentEncodedQuery
            else { return nil }
            let path = components.percentEncodedPath.hasPrefix("/") ? String(components.percentEncodedPath.dropFirst()) : components.percentEncodedPath
            let chapterID = path + "?" + query
            guard let url = try? Self.viewerURL(chapterID, base: baseURL) else { return nil }
            return ChapterInfo(
                id: chapterID, title: HTMLText.plainText(JSON.string(episode["episodeTitle"]) ?? ""),
                number: JSON.double(episode["episodeNo"]), language: language,
                uploadDate: JSON.double(episode["exposureDateMillis"]).map { Date(timeIntervalSince1970: $0 / 1000) },
                url: url)
        }
        return chapters.sorted { ($0.number ?? 0) < ($1.number ?? 0) }
    }

    // MARK: Pages

    public func pageURLs(chapterID: String) async throws -> [URL] {
        let doc = try await document(try Self.viewerURL(chapterID, base: baseURL))
        let urls = doc.all("#_imageList img[data-url]").compactMap { (image: Element) -> URL? in
            HTMLPage.url(image.nonEmptyAttr("data-url"), base: baseURL)
        }
        guard !urls.isEmpty else { throw SourceError.noPages("This WEBTOON episode has no public image pages.") }
        return urls
    }

    // MARK: Helpers

    static func parts(_ mangaID: String) throws -> (kind: String, number: String) {
        guard let match = mangaID.wholeMatch(of: /(webtoon|canvas)\/([0-9]+)/) else {
            throw SourceError.invalidID("This id is not a WEBTOON series.")
        }
        return (String(match.1), String(match.2))
    }

    /// A viewer link on the site only: a plain relative path ending in "/viewer" and its query.
    static func viewerURL(_ chapterID: String, base: URL) throws -> URL {
        guard chapterID.wholeMatch(of: /[A-Za-z0-9_\-%.\/]+\/viewer\?[A-Za-z0-9_\-%.=&]+/) != nil,
              !chapterID.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              let url = URL(string: base.absoluteString + "/" + chapterID), url.host == base.host
        else { throw SourceError.invalidID("This id is not a WEBTOON episode.") }
        return url
    }

    private func request(_ url: URL, accept: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("https://www.webtoons.com", forHTTPHeaderField: "Referer")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        return request
    }

    private func document(_ url: URL) async throws -> Document {
        let request = request(url, accept: "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8")
        return try HTMLPage.parse(try await client.data(for: request), base: baseURL)
    }
}
