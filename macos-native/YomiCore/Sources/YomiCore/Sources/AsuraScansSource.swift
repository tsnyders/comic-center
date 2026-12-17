import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Asura Scans over its JSON API at api.asurascans.com.
///
/// Chapter ids are `seriesSlug::chapterUUID::number`, the Android format, but
/// the number keeps its fraction: Android rounds it, so 10.5 became "11".
public struct AsuraScansSource: MangaSource {
    public let id = "asurascans_en"
    public let name = "AsuraScans"
    public let baseURL = URL(string: "https://asurascans.com")!
    public let language = "en"
    public var imageHeaders: [String: String] {
        ["Referer": "https://asurascans.com/", "Origin": "https://asurascans.com", "User-Agent": Self.userAgent]
    }

    static let api = URL(string: "https://api.asurascans.com/api")!
    static let pageSize = 20
    static let userAgent = "Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 "
        + "(KHTML, like Gecko) Chrome/116.0.0.0 Mobile Safari/537.36"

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
        try await series([("page", String(max(page, 1))), ("order", "rating"), ("limit", String(Self.pageSize))])
    }

    public func latest(page: Int) async throws -> Page<MangaSummary> {
        try await series([("page", String(max(page, 1))), ("order", "updated"), ("limit", String(Self.pageSize))])
    }

    public func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        try await series([("search", query), ("page", String(max(page, 1))), ("limit", String(Self.pageSize))])
    }

    private func series(_ query: [(String, String)]) async throws -> Page<MangaSummary> {
        let body = try await get("series", query)
        let items = Self.dataList(body).compactMap(summary)
        let hasMore = JSON.object(body)?["meta"].flatMap { JSON.object($0)?["has_more"] as? Bool }
        return Page(items: items, hasNextPage: hasMore ?? (items.count >= Self.pageSize))
    }

    func summary(_ value: Any) -> MangaSummary? {
        guard let series = JSON.object(value), let slug = JSON.string(series["slug"]) ?? JSON.string(series["id"]) else {
            return nil
        }
        return MangaSummary(
            id: slug, title: JSON.string(series["title"]) ?? JSON.string(series["name"]) ?? "Unknown",
            coverURL: JSON.url(series["cover"]) ?? JSON.url(series["thumbnail"]),
            url: publicURL(JSON.string(series["public_url"]), slug: slug))
    }

    // MARK: Title

    public func detail(mangaID: String) async throws -> MangaDetail {
        let series = Self.dataMap(try await get("series/\(try Self.checked(mangaID))", []))
        func pick(_ keys: [String]) -> String? { keys.lazy.compactMap { JSON.string(series[$0]) }.first }
        let genres = JSON.array(series["genres"] ?? series["tags"] ?? series["categories"]).compactMap {
            JSON.string($0) ?? JSON.string(JSON.object($0)?["name"])
        }
        return MangaDetail(
            id: mangaID,
            title: pick(["title", "name", "series_title", "titleEnglish", "english_title", "manga_title", "romaji"])
                ?? Self.humanize(slug: mangaID),
            coverURL: pick(["cover", "thumbnail", "image", "cover_url", "coverImage", "poster", "image_url"])
                .flatMap(URL.init(string:)),
            url: publicURL(pick(["public_url"]), slug: mangaID),
            author: pick(["author", "authors"]), artist: pick(["artist", "artists"]),
            // Asura writes descriptions in HTML.
            description: pick(["description", "synopsis", "summary"]).map(HTMLText.plainText).flatMap { $0.isEmpty ? nil : $0 },
            genres: genres, status: MangaStatus(loose: JSON.string(series["status"] ?? series["publishing_status"])))
    }

    // MARK: Chapters

    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let body = try await get("series/\(try Self.checked(mangaID))/chapters", [])
        return Self.dataList(body).compactMap { value -> ChapterInfo? in
            guard let chapter = JSON.object(value) else { return nil }
            let uuid = JSON.string(chapter["slug"]) ?? JSON.string(chapter["uuid"]) ?? JSON.string(chapter["id"]) ?? ""
            let number = JSON.double(chapter["number"] ?? chapter["chapter_number"])
            let label = number.map(Self.format) ?? ""
            return ChapterInfo(
                id: "\(mangaID)::\(uuid)::\(label)",
                title: JSON.string(chapter["title"]) ?? JSON.string(chapter["name"])
                    ?? "Chapter \(label.isEmpty ? "?" : label)",
                number: number,
                uploadDate: JSON.date(chapter["published_at"]) ?? JSON.date(chapter["created_at"]),
                url: baseURL.appendingPathComponent("comics/\(mangaID)/chapter/\(label)"))
        }.sorted { ($0.number ?? 0) < ($1.number ?? 0) }
    }

    /// The chapter number as written: "10", "10.5" — never rounded.
    static func format(_ number: Double) -> String {
        number == number.rounded() && abs(number) < 1e15 ? String(Int64(number)) : String(number)
    }

    // MARK: Pages

    public func pageURLs(chapterID: String) async throws -> [URL] {
        // "slug::uuid::number"; Android's legacy "slug::uuid" is accepted too.
        let parts = chapterID.components(separatedBy: "::")
        guard parts.count >= 2, !parts[0].isEmpty else { throw SourceError.invalidID(chapterID) }
        let slug = try Self.checked(parts[0])
        let uuid = parts[1]
        let number = parts.count >= 3 ? parts[2] : ""

        var attempts: [(String, [(String, String)])] = []
        if !uuid.isEmpty { attempts.append(("series/\(slug)/chapters/\(try Self.checked(uuid))", [])) }
        if !number.isEmpty { attempts.append(("series/\(slug)/chapters", [("number", number)])) }
        if !uuid.isEmpty { attempts.append(("chapters/\(try Self.checked(uuid))", [])) }

        var lastError: (any Error)?
        for (path, query) in attempts {
            do {
                let urls = Self.pageURLs(from: try await get(path, query))
                if !urls.isEmpty { return urls }
            } catch {
                lastError = error
            }
        }
        if let lastError, !(lastError is HTTPStatusError) { throw lastError }
        throw SourceError.noPages(
            "Could not load pages for this AsuraScans chapter. The chapter may have moved or the source changed.")
    }

    static func pageURLs(from body: Any) -> [URL] {
        func url(_ page: Any) -> URL? {
            if let text = JSON.string(page) { return URL(string: text) }
            guard let page = JSON.object(page) else { return nil }
            return ["url", "image", "src", "link"].lazy.compactMap { JSON.url(page[$0]) }.first
        }
        if let pages = JSON.object(JSON.object(JSON.object(body)?["data"])?["chapter"])?["pages"] as? [Any] {
            return pages.compactMap(url)
        }
        let root = JSON.object(body)?["pages"] ?? body
        return dataList(root).compactMap(url)
    }

    // MARK: Helpers

    private func get(_ path: String, _ query: [(String, String)]) async throws -> Any {
        var request = URLRequest(url: Self.api.appending(path: path, query: query))
        request.setValue("https://asurascans.com", forHTTPHeaderField: "Origin")
        request.setValue("https://asurascans.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await client.json(for: request)
    }

    static func dataList(_ body: Any) -> [Any] {
        if let list = body as? [Any] { return list }
        guard let map = JSON.object(body) else { return [] }
        return ["data", "results", "series", "pages", "chapters"].lazy.compactMap { map[$0] as? [Any] }.first ?? []
    }

    static func dataMap(_ body: Any) -> [String: Any] {
        guard let root = JSON.object(body) else { return [:] }
        return ["data", "series", "manga", "item", "result"].lazy.compactMap { JSON.object(root[$0]) }.first ?? root
    }

    func publicURL(_ value: String?, slug: String) -> URL? {
        guard let value else { return baseURL.appendingPathComponent("comics/\(slug)") }
        if value.hasPrefix("http") { return URL(string: value) }
        return URL(string: baseURL.absoluteString + (value.hasPrefix("/") ? value : "/" + value))
    }

    static func humanize(slug: String) -> String {
        let trimmed = slug.replacingOccurrences(of: "_", with: "-")
            .replacing(/-[a-fA-F0-9]{6,}$/, with: "")
        let words = trimmed.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }
        return words.isEmpty ? "Untitled" : words.joined(separator: " ")
    }

    /// Slugs and chapter UUIDs go into the request path; reject anything that could change it.
    static func checked(_ segment: String) throws -> String {
        guard !segment.isEmpty, segment.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw SourceError.invalidID(segment)
        }
        return segment
    }
}
