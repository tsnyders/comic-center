import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// AllManga: GraphQL catalogue at api.allanime.day. Chapter pages are produced
/// by the reader's JavaScript on mkissa.to, so they are captured in the browser.
public struct AllMangaSource: MangaSource {
    public let id = "all_manga_en"
    public let name = "AllManga"
    public let baseURL = URL(string: "https://allmanga.to")!
    public let language = "en"
    public var needsBrowserForPages: Bool { true }

    static let api = URL(string: "https://api.allanime.day/api")!
    static let readerBase = "https://mkissa.to"
    static let coverBase = "https://wp.youtube-anime.com/aln.youtube-anime.com"
    static let defaultPageBase = "https://ytimgf.youtube-anime.com/"
    static let pageSize = 26
    static let pageTimeout: Duration = .seconds(90)
    static let userAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36"

    let client: HTTPClient
    let browser: (any BrowserFetching)?

    /// `clearance` lets a Cloudflare check on the API be passed in the in-app browser.
    public init(
        browser: (any BrowserFetching)? = nil, session: URLSession = .shared, clearance: CloudflareClearance? = nil
    ) {
        self.init(client: HTTPClient(session: session, clearance: clearance), browser: browser)
    }

    init(client: HTTPClient, browser: (any BrowserFetching)?) {
        self.client = client
        self.browser = browser
    }

    public var imageHeaders: [String: String] {
        ["Referer": "https://allmanga.to/", "User-Agent": browser?.userAgent ?? Self.userAgent]
    }

    public func filters() async -> [SourceFilter] {
        [
            .select(SelectFilter(
                name: "Country origin", options: ["All", "Japan", "South Korea", "China"],
                values: ["ALL", "JP", "KR", "CN"])),
            .group(GroupFilter(
                name: "Content", items: [TriStateFilter(name: "Show adult", value: "allowAdult")],
                excludable: false)),
        ]
    }

    // MARK: Listings

    public func popular(page: Int) async throws -> Page<MangaSummary> {
        let data = try await query(Self.popularQuery, [
            "type": "manga", "size": Self.pageSize, "page": max(page, 1), "dateRange": 7,
        ])
        let items = JSON.array(JSON.object(data["queryPopular"])?["recommendations"])
            .compactMap { JSON.object($0)?["anyCard"] }.compactMap(summary)
        return Page(items: items, hasNextPage: !items.isEmpty)
    }

    public func latest(page: Int) async throws -> Page<MangaSummary> {
        try await mangas("", page: page, countryOrigin: "ALL", allowAdult: false)
    }

    public func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        var countryOrigin = "ALL"
        var allowAdult = false
        for filter in filters {
            switch filter {
            case .select(let select) where select.name == "Country origin": countryOrigin = select.value
            case .group(let group) where group.name == "Content": allowAdult = group.included.contains("allowAdult")
            default: break
            }
        }
        return try await mangas(query, page: page, countryOrigin: countryOrigin, allowAdult: allowAdult)
    }

    private func mangas(_ text: String, page: Int, countryOrigin: String, allowAdult: Bool) async throws -> Page<MangaSummary> {
        let data = try await query(Self.mangasQuery, [
            "search": ["query": text, "allowAdult": allowAdult, "allowUnknown": false, "sortBy": "Recent"],
            "limit": Self.pageSize, "page": max(page, 1), "translationType": "sub", "countryOrigin": countryOrigin,
        ])
        let items = JSON.array(JSON.object(data["mangas"])?["edges"]).compactMap(summary)
        return Page(items: items, hasNextPage: items.count >= Self.pageSize)
    }

    func summary(_ value: Any) -> MangaSummary? {
        guard let manga = JSON.object(value), let mangaID = JSON.string(manga["_id"]) else { return nil }
        return MangaSummary(
            id: mangaID, title: Self.title(manga), coverURL: Self.cover(JSON.string(manga["thumbnail"])),
            url: baseURL.appendingPathComponent("manga/\(mangaID)"))
    }

    // MARK: Title

    public func detail(mangaID: String) async throws -> MangaDetail {
        let manga = try await fetchManga(mangaID)
        return MangaDetail(
            id: JSON.string(manga["_id"]) ?? mangaID, title: Self.title(manga),
            coverURL: Self.cover(JSON.string(manga["thumbnail"])),
            url: baseURL.appendingPathComponent("manga/\(mangaID)"),
            author: JSON.array(manga["authors"]).lazy.compactMap(JSON.string).first,
            description: JSON.string(manga["description"]),
            genres: JSON.array(manga["genres"]).compactMap(JSON.string),
            status: MangaStatus(loose: JSON.string(manga["status"])))
    }

    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let manga = try await fetchManga(mangaID)
        let numbers = JSON.array(JSON.object(manga["availableChaptersDetail"])?["sub"]).compactMap(JSON.string)
        return numbers.map { number in
            ChapterInfo(
                id: "\(mangaID)|\(number)", title: "Chapter \(number)", number: Double(number), language: "en",
                url: baseURL.appendingPathComponent("manga/\(mangaID)/chapter-\(number)-sub"))
        }.sorted { ($0.number ?? -.infinity) > ($1.number ?? -.infinity) }
    }

    private func fetchManga(_ mangaID: String) async throws -> [String: Any] {
        guard let manga = JSON.object(try await query(Self.detailQuery, ["id": mangaID])["manga"]) else {
            throw SourceError.invalidResponse("AllManga returned no details for this title.")
        }
        return manga
    }

    // MARK: Pages

    public func pageURLs(chapterID: String) async throws -> [URL] {
        let parts = chapterID.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              let mangaPage = URL(string: "\(Self.readerBase)/manga/\(parts[0])") else {
            throw SourceError.invalidID("AllManga chapter ID is invalid.")
        }
        guard let browser else { throw BrowserError.unavailable }
        let navigate = Self.navigationScript("/manga/\(parts[0])/chapter-\(parts[1])-sub")
        func capture() async throws -> [String: Any] {
            let data = try await browser.capture(
                url: mangaPage, hookScript: Self.pagesHook, channel: "yomiAllManga",
                afterLoadScript: navigate, timeout: Self.pageTimeout, interactive: true)
            return JSON.object(try? JSONSerialization.jsonObject(with: data)) ?? [:]
        }
        var payload = try await capture()
        // A GraphQL error usually means the security overlay interrupted; try once more.
        if Self.graphQLError(payload) != nil { payload = try await capture() }
        if let error = Self.graphQLError(payload) {
            throw SourceError.invalidResponse("AllManga pages: \(error)")
        }
        return try Self.pageURLs(from: payload, chapter: String(parts[1]))
    }

    static func pageURLs(from payload: [String: Any], chapter: String) throws -> [URL] {
        let pages = JSON.object(payload["chapterPages"]) ?? JSON.object(JSON.object(payload["data"])?["chapterPages"])
        if let edge = JSON.object(JSON.array(pages?["edges"]).first) {
            // The site's own query names the image host serverUrl; older payloads used pictureUrlHead.
            let head = JSON.string(edge["serverUrl"]) ?? JSON.string(edge["pictureUrlHead"])
            let urls = JSON.array(edge["pictureUrls"]).compactMap { picture in
                JSON.string(JSON.object(picture)?["url"]).flatMap { pageURL(head: head, path: $0) }
            }
            if !urls.isEmpty { return urls }
        }
        throw SourceError.noPages("AllManga returned no pages for chapter \(chapter).")
    }

    static func pageURL(head: String?, path: String) -> URL? {
        if path.hasPrefix("http://") || path.hasPrefix("https://") { return URL(string: path) }
        if path.hasPrefix("//") { return URL(string: "https:" + path) }
        var base = head ?? defaultPageBase
        if base.hasPrefix("//") {
            base = "https:" + base
        } else if !base.hasPrefix("http://") && !base.hasPrefix("https://") {
            base = "https://" + base
        }
        return URL(string: trimmed(base, trailing: "/") + "/" + trimmed(path, leading: "/"))
    }

    static func graphQLError(_ payload: [String: Any]) -> String? {
        guard let first = JSON.array(payload["errors"]).first else { return nil }
        return (JSON.object(first).map { JSON.string($0["message"]) } ?? JSON.string(first)) ?? "unknown error"
    }

    // MARK: Helpers

    private func query(_ text: String, _ variables: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: Self.api)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": text, "variables": variables])
        for (name, value) in [
            ("Origin", "https://allmanga.to"), ("Referer", "https://allmanga.to/"), ("User-Agent", Self.userAgent),
            ("Content-Type", "application/json"), ("Accept", "application/json"),
        ] {
            request.setValue(value, forHTTPHeaderField: name)
        }
        guard let body = JSON.object(try await client.json(for: request)) else {
            throw SourceError.invalidResponse("AllManga API returned an invalid response.")
        }
        if let error = Self.graphQLError(body) {
            throw SourceError.invalidResponse("AllManga API: \(error)")
        }
        guard let data = JSON.object(body["data"]) else {
            throw SourceError.invalidResponse("AllManga API returned no data.")
        }
        return data
    }

    static func title(_ manga: [String: Any]) -> String {
        JSON.string(manga["englishName"]) ?? JSON.string(manga["name"]) ?? "Unknown title"
    }

    static func cover(_ thumbnail: String?) -> URL? {
        guard let thumbnail else { return nil }
        if thumbnail.hasPrefix("http://") || thumbnail.hasPrefix("https://") { return URL(string: thumbnail) }
        if thumbnail.hasPrefix("//") { return URL(string: "https:" + thumbnail) }
        return URL(string: "\(coverBase)/\(trimmed(thumbnail, leading: "/"))?w=250")
    }

    private static func trimmed(_ text: String, leading: Character? = nil, trailing: Character? = nil) -> String {
        var text = Substring(text)
        if let leading { text = text.drop { $0 == leading } }
        if let trailing { while text.last == trailing { text = text.dropLast() } }
        return String(text)
    }

    // MARK: Queries and scripts (verbatim from the Android source)

    static let mangasQuery = #"""
query($search:SearchInput,$limit:Int,$page:Int,$translationType:VaildTranslationTypeMangaEnumType,$countryOrigin:VaildCountryOriginEnumType){
  mangas(search:$search,limit:$limit,page:$page,translationType:$translationType,countryOrigin:$countryOrigin){
    edges{_id name englishName thumbnail lastChapterInfo}
  }
}
"""#

    static let popularQuery = #"""
query($type:VaildPopularTypeEnumType!,$size:Int!,$page:Int,$dateRange:Int){
  queryPopular(type:$type,size:$size,page:$page,dateRange:$dateRange){
    recommendations{anyCard{_id name englishName thumbnail}}
  }
}
"""#

    static let detailQuery = #"""
query($id:String!){
  manga(_id:$id){
    _id name englishName thumbnail description authors genres status
    availableChaptersDetail lastChapterInfo
  }
}
"""#

    static let pagesHook = #"""
(() => {
  const postChapterPages = (data) => {
    // The site retries this request after its security overlay is solved.
    // Keep capture alive so BrowserHost can show that overlay.
    if (data && Array.isArray(data.errors) && data.errors.some(
      (error) => error && error.message === 'NEED_CAPTCHA'
    )) return;
    if (
      (data && data.chapterPages) ||
      (data && data.data && data.data.chapterPages) ||
      (data && Array.isArray(data.errors) && data.errors.length)
    ) {
      window.yomiAllManga.postMessage(JSON.stringify(data));
    }
  };

  const originalJson = Response.prototype.json;
  Response.prototype.json = function() {
    return originalJson.call(this).then((data) => {
      postChapterPages(data);
      return data;
    });
  };

  const originalParse = JSON.parse;
  JSON.parse = function(...args) {
    const data = originalParse.apply(this, args);
    postChapterPages(data);
    return data;
  };

  // The reader uses a clean iframe realm to parse pages, bypassing our hook.
  // Keep parsing in this document, but preserve real captcha frames.
  const contentWindow = Object.getOwnPropertyDescriptor(
    HTMLIFrameElement.prototype, 'contentWindow'
  ).get;
  const neuter = (element) => {
    if (element.tagName && element.tagName.toUpperCase() === 'IFRAME') {
      Object.defineProperty(element, 'contentWindow', {
        get: () => /^https:\/\/(challenges\.cloudflare\.com|www\.google\.com|www\.recaptcha\.net)\//.test(element.src)
          ? contentWindow.call(element) : null,
        configurable: false,
      });
    }
    return element;
  };
  for (const name of ['createElement', 'createElementNS']) {
    const original = Document.prototype[name];
    Document.prototype[name] = function(...args) {
      return neuter(original.apply(this, args));
    };
  }
})();
"""#

    /// Loads the manga page, then navigates to the chapter inside the SPA:
    /// the reader handles data-href clicks after it mounts.
    static func navigationScript(_ path: String) -> String {
        // A JSON string literal is a safe JavaScript string literal.
        let encoded = (try? JSONSerialization.data(withJSONObject: [path])) ?? Data("[\"\"]".utf8)
        let chapterPath = String(decoding: encoded, as: UTF8.self).dropFirst().dropLast()
        return #"""
(() => {
  const go = () => {
    const a = document.createElement('a');
    a.href = a.dataset.href = \#(chapterPath);
    document.body.append(a);
    a.click();
    a.remove();
  };
  let attempts = 0;
  const check = () => {
    if (document.querySelector('[data-href]')) {
      go();
    } else if (attempts++ < 300) {
      setTimeout(check, 50);
    }
  };
  check();
})();
"""#
    }
}
