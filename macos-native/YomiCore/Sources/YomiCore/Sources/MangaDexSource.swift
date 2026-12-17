import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// MangaDex over its public API. Unlike the Android source it stays inside the
/// documented limits (about 5 requests a second, 40 a minute for `/at-home`)
/// and waits out a 429 instead of failing.
public struct MangaDexSource: MangaSource {
    public let id = "mangadex_en_v5"
    public let name = "MangaDex"
    public let baseURL = URL(string: "https://mangadex.org")!
    public let language = "en"
    /// MangaDex asks clients to identify themselves and not to fake a browser or Referer.
    public var imageHeaders: [String: String] { ["User-Agent": Self.userAgent] }

    static let userAgent = "Yomi (macOS)"
    static let api = URL(string: "https://api.mangadex.org")!
    static let covers = "https://uploads.mangadex.org/covers"
    static let pageSize = 20
    static let feedPageSize = 96
    static let defaultRatings = ["safe", "suggestive", "erotica"]

    let client: HTTPClient
    let settings: SourceSettings
    /// `/at-home/server` has its own, stricter limit on top of the global one.
    let atHomeLimiter: RateLimiter
    private let tagCache = TagCache()

    public init(database: AppDatabase? = nil, session: URLSession = .shared) {
        self.init(
            settings: SourceSettings(sourceID: "mangadex_en_v5", database: database),
            client: HTTPClient(
                session: session, limiter: RateLimiter(permits: 5, per: .seconds(1)),
                userAgent: Self.userAgent),
            atHomeLimiter: RateLimiter(permits: 40, per: .seconds(60)))
    }

    init(settings: SourceSettings, client: HTTPClient, atHomeLimiter: RateLimiter) {
        self.settings = settings
        self.client = client
        self.atHomeLimiter = atHomeLimiter
    }

    public var preferences: [SourcePreference] {
        [
            .multiSelect(
                key: "contentRating", title: "Content rating",
                options: ["Safe", "Suggestive", "Erotica", "Pornographic"],
                values: ["safe", "suggestive", "erotica", "pornographic"],
                defaultValue: Self.defaultRatings),
            .multiSelect(
                key: "languages", title: "Chapter languages",
                options: [
                    "English", "Japanese", "Korean", "Chinese", "Spanish", "Portuguese (BR)",
                    "French", "German", "Russian", "Italian", "Indonesian", "Vietnamese",
                ],
                values: ["en", "ja", "ko", "zh", "es", "pt-br", "fr", "de", "ru", "it", "id", "vi"],
                defaultValue: ["en"]),
            .toggle(key: "dataSaver", title: "Data saver (smaller pages)", defaultValue: false),
        ]
    }

    static let sortName = "Sort"
    static let ratingName = "Content rating"
    static let statusName = "Status"
    static let demographicName = "Demographic"
    static let tagsName = "Tags"

    public func filters() async -> [SourceFilter] {
        func group(_ name: String, _ items: [(String, String)]) -> SourceFilter {
            .group(GroupFilter(
                name: name, items: items.map { TriStateFilter(name: $0.0, value: $0.1) }, excludable: false))
        }
        var filters: [SourceFilter] = [
            .sort(SortFilter(
                name: Self.sortName,
                options: ["Relevance", "Followed", "Latest upload", "Rating", "Created", "Updated", "Title", "Year"],
                values: [
                    "relevance", "followedCount", "latestUploadedChapter", "rating",
                    "createdAt", "updatedAt", "title", "year",
                ])),
            group(Self.ratingName, [
                ("Safe", "safe"), ("Suggestive", "suggestive"), ("Erotica", "erotica"), ("Pornographic", "pornographic"),
            ]),
            group(Self.statusName, [
                ("Ongoing", "ongoing"), ("Completed", "completed"), ("Hiatus", "hiatus"), ("Cancelled", "cancelled"),
            ]),
            group(Self.demographicName, [
                ("Shounen", "shounen"), ("Shoujo", "shoujo"), ("Josei", "josei"), ("Seinen", "seinen"), ("None", "none"),
            ]),
        ]
        let tags = (try? await allTags()) ?? []
        if !tags.isEmpty {
            filters.append(.group(GroupFilter(
                name: Self.tagsName, items: tags.map { TriStateFilter(name: $0.name, value: $0.id) })))
        }
        return filters
    }

    // MARK: Listings

    public func popular(page: Int) async throws -> Page<MangaSummary> {
        try await list(page: page, extra: [("order[followedCount]", "desc")])
    }

    public func latest(page: Int) async throws -> Page<MangaSummary> {
        try await list(page: page, extra: [("order[latestUploadedChapter]", "desc")])
    }

    public func byGenre(_ genre: GenreOption, page: Int) async throws -> Page<MangaSummary> {
        try await list(page: page, extra: [("includedTags[]", genre.id), ("order[followedCount]", "desc")])
    }

    public func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var params: [(String, String)] = title.isEmpty ? [] : [("title", title)]
        var ratings: [String]?
        var sortKey = "relevance"
        var ascending = false
        for filter in filters {
            switch filter {
            case .sort(let sort):
                sortKey = sort.value
                ascending = sort.ascending
            case .group(let group):
                let included = group.included
                switch group.name {
                case Self.ratingName where !included.isEmpty: ratings = included
                case Self.statusName: params += included.map { ("status[]", $0) }
                case Self.demographicName: params += included.map { ("publicationDemographic[]", $0) }
                case Self.tagsName:
                    params += included.map { ("includedTags[]", $0) }
                    params += group.excluded.map { ("excludedTags[]", $0) }
                default: break
                }
            default: break
            }
        }
        // The API rejects order[relevance] when there is no title to rank by.
        if sortKey == "relevance" && title.isEmpty { sortKey = "followedCount" }
        params.append(("order[\(sortKey)]", ascending ? "asc" : "desc"))
        return try await list(page: page, extra: params, ratings: ratings)
    }

    public func genres() async throws -> [GenreOption] {
        try await allTags().filter(\.isGenre).map { GenreOption(id: $0.id, name: $0.name) }
    }

    private func list(page: Int, extra: [(String, String)], ratings: [String]? = nil) async throws -> Page<MangaSummary> {
        let page = max(page, 1)
        let languages = settings.strings("languages", default: ["en"])
        let ratings = ratings ?? settings.strings("contentRating", default: Self.defaultRatings)
        var query = languages.map { ("availableTranslatedLanguage[]", $0) }
        query += ratings.map { ("contentRating[]", $0) }
        query += [
            ("includes[]", "cover_art"),
            ("limit", String(Self.pageSize)),
            ("offset", String((page - 1) * Self.pageSize)),
        ]
        let body = try await get("manga", query + extra)
        let items = JSON.array(body["data"]).compactMap(summary)
        let total = Int(JSON.double(body["total"]) ?? 0)
        return Page(items: items, hasNextPage: page * Self.pageSize < total)
    }

    func summary(_ value: Any) -> MangaSummary? {
        guard let manga = JSON.object(value), let mangaID = JSON.string(manga["id"]) else { return nil }
        let attributes = JSON.object(manga["attributes"]) ?? [:]
        return MangaSummary(
            id: mangaID, title: Self.localized(attributes["title"]) ?? "Unknown",
            coverURL: Self.cover(mangaID: mangaID, relationships: manga["relationships"]),
            url: baseURL.appendingPathComponent("manga/\(mangaID)"))
    }

    // MARK: Title

    public func detail(mangaID: String) async throws -> MangaDetail {
        let body = try await get(
            "manga/\(try Self.checked(mangaID))",
            [("includes[]", "cover_art"), ("includes[]", "author"), ("includes[]", "artist")])
        guard let data = JSON.object(body["data"]), let attributes = JSON.object(data["attributes"]) else {
            throw SourceError.invalidResponse("MangaDex returned no title data.")
        }
        func person(_ type: String) -> String? {
            JSON.array(data["relationships"]).lazy.compactMap(JSON.object)
                .first { $0["type"] as? String == type }
                .flatMap { JSON.string(JSON.object($0["attributes"])?["name"]) }
        }
        let genres = JSON.array(attributes["tags"]).compactMap { tag -> String? in
            guard let tag = JSON.object(tag), let tagAttributes = JSON.object(tag["attributes"]),
                  tagAttributes["group"] as? String == "genre" else { return nil }
            return JSON.string(JSON.object(tagAttributes["name"])?["en"])
        }
        return MangaDetail(
            id: mangaID, title: Self.localized(attributes["title"]) ?? "Unknown",
            coverURL: Self.cover(mangaID: mangaID, relationships: data["relationships"]),
            url: baseURL.appendingPathComponent("manga/\(mangaID)"),
            author: person("author"), artist: person("artist"),
            description: Self.localized(attributes["description"]),
            genres: genres, status: MangaStatus(loose: JSON.string(attributes["status"])))
    }

    public func chapters(mangaID: String) async throws -> [ChapterInfo] {
        let path = "manga/\(try Self.checked(mangaID))/feed"
        let languages = settings.strings("languages", default: ["en"])
        var chapters: [ChapterInfo] = []
        var offset = 0
        while true {
            var query = languages.map { ("translatedLanguage[]", $0) }
            query += [
                ("order[chapter]", "asc"), ("includes[]", "scanlation_group"),
                ("limit", String(Self.feedPageSize)), ("offset", String(offset)),
            ]
            let body = try await get(path, query)
            let items = JSON.array(body["data"])
            chapters += items.compactMap(chapter)
            offset += items.count
            let total = Int(JSON.double(body["total"]) ?? 0)
            if items.isEmpty || offset >= total { break }
        }
        return chapters
    }

    func chapter(_ value: Any) -> ChapterInfo? {
        guard let item = JSON.object(value), let chapterID = JSON.string(item["id"]),
              let attributes = JSON.object(item["attributes"]) else { return nil }
        // Chapters hosted elsewhere (official sites) have no pages on MangaDex.
        if JSON.string(attributes["externalUrl"]) != nil { return nil }
        let number = JSON.string(attributes["chapter"])
        let scanlator = JSON.array(item["relationships"]).lazy.compactMap(JSON.object)
            .first { $0["type"] as? String == "scanlation_group" }
            .flatMap { JSON.string(JSON.object($0["attributes"])?["name"]) }
        return ChapterInfo(
            id: chapterID,
            title: JSON.string(attributes["title"]) ?? "Chapter \(number ?? "?")",
            number: JSON.double(number), volume: JSON.double(attributes["volume"]),
            scanlator: scanlator, language: JSON.string(attributes["translatedLanguage"]),
            uploadDate: JSON.date(attributes["publishAt"]),
            url: baseURL.appendingPathComponent("chapter/\(chapterID)"))
    }

    public func pageURLs(chapterID: String) async throws -> [URL] {
        let dataSaver = settings.bool("dataSaver", default: false)
        try await atHomeLimiter.acquire()
        let body = try await get("at-home/server/\(try Self.checked(chapterID))", [])
        guard let base = JSON.string(body["baseUrl"]), let chapter = JSON.object(body["chapter"]),
              let hash = JSON.string(chapter["hash"]) else {
            throw SourceError.invalidResponse("MangaDex returned no page server.")
        }
        let folder = dataSaver ? "data-saver" : "data"
        let urls = JSON.array(chapter[dataSaver ? "dataSaver" : "data"]).compactMap { file in
            JSON.string(file).flatMap { URL(string: "\(base)/\(folder)/\(hash)/\($0)") }
        }
        if urls.isEmpty { throw SourceError.noPages("This chapter has no pages on MangaDex.") }
        return urls
    }

    // MARK: Helpers

    private func get(_ path: String, _ query: [(String, String)]) async throws -> [String: Any] {
        let body = try await client.json(for: URLRequest(url: Self.api.appending(path: path, query: query)))
        guard let object = JSON.object(body) else {
            throw SourceError.invalidResponse("MangaDex returned an unexpected response.")
        }
        return object
    }

    private func allTags() async throws -> [Tag] {
        if let cached = await tagCache.tags { return cached }
        let body = try await get("manga/tag", [])
        let tags = JSON.array(body["data"]).compactMap { value -> Tag? in
            guard let tag = JSON.object(value), let tagID = JSON.string(tag["id"]),
                  let attributes = JSON.object(tag["attributes"]),
                  let name = JSON.string(JSON.object(attributes["name"])?["en"]) else { return nil }
            return Tag(id: tagID, name: name, isGenre: attributes["group"] as? String == "genre")
        }.sorted { $0.name < $1.name }
        await tagCache.store(tags)
        return tags
    }

    /// MangaDex ids are UUIDs; anything else would change the request path.
    static func checked(_ id: String) throws -> String {
        guard UUID(uuidString: id) != nil else { throw SourceError.invalidID(id) }
        return id
    }

    /// English, else the first other language in key order.
    static func localized(_ value: Any?) -> String? {
        guard let map = JSON.object(value) else { return nil }
        return JSON.string(map["en"]) ?? map.keys.sorted().lazy.compactMap { JSON.string(map[$0]) }.first
    }

    static func cover(mangaID: String, relationships: Any?) -> URL? {
        JSON.array(relationships).lazy.compactMap(JSON.object)
            .first { $0["type"] as? String == "cover_art" }
            .flatMap { JSON.string(JSON.object($0["attributes"])?["fileName"]) }
            .flatMap { URL(string: "\(covers)/\(mangaID)/\($0).512.jpg") }
    }
}

struct Tag: Sendable, Hashable {
    let id: String
    let name: String
    let isGenre: Bool
}

private actor TagCache {
    var tags: [Tag]?
    func store(_ tags: [Tag]) { self.tags = tags }
}
