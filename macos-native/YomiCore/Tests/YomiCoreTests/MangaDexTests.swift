import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

private let soloLeveling = "32d76d19-8a05-4db0-9fc2-e0b0648fe9d0"

private func mangaDex(_ transport: FixtureTransport, database: AppDatabase? = nil) -> MangaDexSource {
    MangaDexSource(
        settings: SourceSettings(sourceID: "mangadex_en_v5", database: database),
        client: transport.client, atHomeLimiter: RateLimiter(permits: 40, per: .seconds(60)))
}

@Test func mangaDexPopularParsesListingAndPrefs() async throws {
    let transport = FixtureTransport([route("/manga", "mangadex/popular.json")])
    let db = try AppDatabase.inMemory()
    try SourceSettings(sourceID: "mangadex_en_v5", database: db).set("languages", ["en", "ja"])
    let page = try await mangaDex(transport, database: db).popular(page: 2)

    #expect(page.items.count == 3)
    #expect(page.hasNextPage)
    let first = try #require(page.items.first)
    #expect(first.id == soloLeveling)
    #expect(first.coverURL?.absoluteString.hasPrefix("https://uploads.mangadex.org/covers/\(soloLeveling)/") == true)
    #expect(first.coverURL?.absoluteString.hasSuffix(".512.jpg") == true)
    #expect(first.url?.absoluteString == "https://mangadex.org/manga/\(soloLeveling)")

    let request = try #require(transport.requests.first)
    #expect(request.query("availableTranslatedLanguage[]") == ["en", "ja"])
    #expect(request.query("contentRating[]") == ["safe", "suggestive", "erotica"])
    #expect(request.query("offset") == ["20"])
    #expect(request.query("order[followedCount]") == ["desc"])
}

@Test func mangaDexSearchMapsFilters() async throws {
    let transport = FixtureTransport([route("/manga", "mangadex/popular.json")])
    let source = mangaDex(transport)
    let filters: [SourceFilter] = [
        .sort(SortFilter(name: "Sort", options: ["Relevance"], values: ["relevance"])),
        .group(GroupFilter(name: "Content rating", items: [TriStateFilter(name: "Safe", value: "safe", state: .include)])),
        .group(GroupFilter(name: "Tags", items: [
            TriStateFilter(name: "Action", value: "t-action", state: .include),
            TriStateFilter(name: "Gore", value: "t-gore", state: .exclude),
        ])),
    ]
    _ = try await source.search("  ", page: 1, filters: filters)
    let request = try #require(transport.requests.first)
    #expect(request.query("title").isEmpty)
    // No title to rank by: relevance falls back to follows.
    #expect(request.query("order[followedCount]") == ["desc"])
    #expect(request.query("contentRating[]") == ["safe"])
    #expect(request.query("includedTags[]") == ["t-action"])
    #expect(request.query("excludedTags[]") == ["t-gore"])
}

@Test func mangaDexGenresAndTagFilter() async throws {
    let transport = FixtureTransport([route("/manga/tag", "mangadex/tags.json")])
    let source = mangaDex(transport)
    let genres = try await source.genres()
    #expect(genres.contains(GenreOption(id: "391b0423-d847-456f-aff0-8b0cfc03066b", name: "Action")))
    #expect(genres == genres.sorted { $0.name < $1.name })
    let filters = await source.filters()
    guard case .group(let tags)? = filters.last else { Issue.record("no tag filter"); return }
    #expect(tags.name == "Tags")
    #expect(tags.items.count > genres.count)
    #expect(transport.requests.count == 1, "tags are cached")
}

@Test func mangaDexDetail() async throws {
    let transport = FixtureTransport([route("/manga/\(soloLeveling)", "mangadex/detail.json")])
    let detail = try await mangaDex(transport).detail(mangaID: soloLeveling)
    #expect(detail.title == "Na Honjaman Level-Up")
    #expect(detail.status == .completed)
    #expect(detail.author != nil)
    #expect(detail.artist != nil)
    #expect(detail.description?.isEmpty == false)
    #expect(detail.genres.contains("Action"))
    #expect(detail.coverURL?.absoluteString.hasSuffix(".512.jpg") == true)
    #expect(transport.requests.first?.query("includes[]") == ["cover_art", "author", "artist"])
}

@Test func mangaDexRejectsNonUUIDIDs() async {
    let source = mangaDex(FixtureTransport([]))
    await #expect(throws: SourceError.invalidID("../at-home")) { try await source.detail(mangaID: "../at-home") }
}

@Test func mangaDexChaptersPageThroughFeedAndSkipExternal() async throws {
    let transport = FixtureTransport([
        route("/feed", query: "offset=0", "mangadex/feed_1.json"),
        route("/feed", query: "offset=4", "mangadex/feed_2.json"),
    ])
    let chapters = try await mangaDex(transport).chapters(mangaID: soloLeveling)
    #expect(transport.requests.count == 2)
    #expect(chapters.map(\.number) == [10, 10.5, 11, 12])
    #expect(chapters[0].title == "The Hunter")
    #expect(chapters[1].title == "Chapter 10.5")
    #expect(chapters[0].uploadDate != nil)
    #expect(chapters[0].language == "en")
    #expect(chapters[0].url?.absoluteString == "https://mangadex.org/chapter/\(chapters[0].id)")
}

@Test func mangaDexPagesHonourDataSaver() async throws {
    let transport = FixtureTransport([route("/at-home/server/\(soloLeveling)", "mangadex/athome.json")])
    let db = try AppDatabase.inMemory()
    let source = mangaDex(transport, database: db)
    let full = try await source.pageURLs(chapterID: soloLeveling)
    #expect(full.first?.absoluteString.hasPrefix(
        "https://cmdxd98sb0x3yprd.mangadex.network/data/3cb14c30fb71c9daabb666aa2f772b05/1-") == true)
    try SourceSettings(sourceID: source.id, database: db).set("dataSaver", true)
    let saver = try await source.pageURLs(chapterID: soloLeveling)
    #expect(saver.count == full.count)
    #expect(saver.first?.absoluteString.contains("/data-saver/") == true)
}

// MARK: 429 handling

@Test func clientRetriesAfter429UsingRetryAfter() async throws {
    let attempts = Locked(0)
    let waits = Locked<[Duration]>([])
    var client = HTTPClient { request in
        let n = attempts.withLock { $0 += 1; return $0 }
        let headers = n == 1 ? ["Retry-After": "3"] : [:]
        let response = HTTPURLResponse(
            url: request.url!, statusCode: n == 1 ? 429 : 200, httpVersion: nil, headerFields: headers)!
        return (Data("{}".utf8), response)
    }
    client.sleep = { duration in waits.withLock { $0.append(duration) } }
    _ = try await client.data(for: URLRequest(url: URL(string: "https://api.mangadex.org/manga")!))
    #expect(attempts.withLock { $0 } == 2)
    #expect(waits.withLock { $0 } == [.seconds(3)])
}

@Test func clientGivesUpAfterRetriesOrLongWaits() async throws {
    let attempts = Locked(0)
    var client = HTTPClient { request in
        attempts.withLock { $0 += 1 }
        return (Data(), HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: [:])!)
    }
    client.sleep = { _ in }
    let request = URLRequest(url: URL(string: "https://api.mangadex.org/manga")!)
    await #expect(throws: HTTPStatusError(status: 429, url: request.url)) { try await client.data(for: request) }
    #expect(attempts.withLock { $0 } == 3)

    attempts.withLock { $0 = 0 }
    client = HTTPClient { request in
        attempts.withLock { $0 += 1 }
        return (Data(), HTTPURLResponse(
            url: request.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "3600"])!)
    }
    await #expect(throws: HTTPStatusError.self) { try await client.data(for: request) }
    #expect(attempts.withLock { $0 } == 1)
}

@Test func retryDelayReadsEveryHeaderForm() {
    let url = URL(string: "https://api.mangadex.org")!
    let now = Date(timeIntervalSince1970: 1_797_506_100)
    func delay(_ headers: [String: String]) -> Duration? {
        HTTPClient.retryDelay(
            HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: headers)!, now: now)
    }
    #expect(delay(["Retry-After": "2"]) == .seconds(2))
    #expect(delay(["Retry-After": "Thu, 17 Dec 2026 11:15:10 GMT"]) == .seconds(10))
    #expect(delay(["X-RateLimit-Retry-After": "1797506138"]) == .seconds(38))
    #expect(delay([:]) == nil)
}

@Test func pausedLimiterHoldsEveryCaller() async throws {
    let limiter = RateLimiter(permits: 100, per: .seconds(1))
    await limiter.pause(for: .milliseconds(150))
    let clock = ContinuousClock()
    let start = clock.now
    try await limiter.acquire()
    #expect(clock.now - start >= .milliseconds(140))
}

// MARK: Live (opt-in: YOMI_LIVE_TESTS=1)

@Test(.enabled(if: ProcessInfo.processInfo.environment["YOMI_LIVE_TESTS"] == "1"))
func mangaDexLive() async throws {
    let source = MangaDexSource()
    let popular = try await source.popular(page: 1)
    let first = try #require(popular.items.first)
    let chapters = try await source.chapters(mangaID: first.id)
    #expect(!chapters.isEmpty)
    if let chapter = chapters.last {
        #expect(try await !source.pageURLs(chapterID: chapter.id).isEmpty)
    }
}
