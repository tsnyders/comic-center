import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import GRDB
import Testing
@testable import YomiCore

private struct StubSource: MangaSource {
    let id: String
    var isNSFW = false
    var name: String { id }
    var baseURL: URL { URL(string: "https://example.org")! }
    var language: String { "en" }
    var imageHeaders: [String: String] { ["Referer": "https://example.org/"] }
    func popular(page: Int) async throws -> Page<MangaSummary> { Page(items: [], hasNextPage: false) }
    func latest(page: Int) async throws -> Page<MangaSummary> { Page(items: [], hasNextPage: false) }
    func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        Page(items: [], hasNextPage: false)
    }
    func detail(mangaID: String) async throws -> MangaDetail { throw SourceError.invalidID(mangaID) }
    func chapters(mangaID: String) async throws -> [ChapterInfo] { [] }
    func pageURLs(chapterID: String) async throws -> [URL] { [] }
}

@Test func registryKeepsFirstSourcePerID() {
    let registry = SourceRegistry([StubSource(id: "a"), StubSource(id: "b"), StubSource(id: "a")])
    #expect(registry.all.map(\.id) == ["a", "b"])
    #expect(registry["b"]?.id == "b")
    #expect(registry["z"] == nil)
}

@Test func browseHidesNSFWSourcesButLibraryTitlesFromThemStay() throws {
    let registry = SourceRegistry([StubSource(id: "safe"), StubSource(id: "adult", isNSFW: true)])
    #expect(registry.browsable(showingNSFW: false).map(\.id) == ["safe"])
    #expect(registry.browsable(showingNSFW: true).map(\.id) == ["safe", "adult"])
    #expect(registry["adult"]?.isNSFW == true)

    let db = try AppDatabase.inMemory()
    try db.writer.write { db in
        var manga = MangaRecord(sourceID: "adult", sourceMangaID: "m", title: "Hidden source title", inLibrary: true)
        try manga.insert(db)
    }
    #expect(try db.libraryPage(LibraryQuery()).items.map(\LibraryEntry.sourceID) == ["adult"])
}

@Test func imageRequestCarriesSourceHeaders() {
    let request = StubSource(id: "a").imageRequest(for: URL(string: "https://img.example.org/1.jpg")!)
    #expect(request.value(forHTTPHeaderField: "Referer") == "https://example.org/")
}

@Test func filterValuesFallBackToLabels() {
    let select = SelectFilter(name: "Origin", options: ["All", "Japan"], values: ["ALL", "JP"], selectedIndex: 1)
    #expect(select.value == "JP")
    let sort = SortFilter(name: "Sort", options: ["Popular"], selectedIndex: 9)
    #expect(sort.value == "Popular")
    let group = GroupFilter(name: "Tags", items: [
        TriStateFilter(name: "Action", value: "t1", state: .include),
        TriStateFilter(name: "Drama", value: "t2", state: .exclude),
        TriStateFilter(name: "Comedy"),
    ])
    #expect(group.included == ["t1"])
    #expect(group.excluded == ["t2"])
}

@Test func sourceSettingsRoundTripAndFallBack() throws {
    let db = try AppDatabase.inMemory()
    let settings = SourceSettings(sourceID: "mangadex_en_v5", database: db)
    #expect(settings.strings("languages", default: ["en"]) == ["en"])
    try settings.set("languages", ["en", "ja"])
    try settings.set("dataSaver", true)
    #expect(settings.strings("languages", default: []) == ["en", "ja"])
    #expect(settings.bool("dataSaver", default: false))
    // A value of the wrong type falls back instead of failing the request.
    #expect(settings.string("dataSaver", default: "x") == "x")
    #expect(SourceSettings(sourceID: "other", database: db).bool("dataSaver", default: false) == false)
    #expect(SourceSettings(sourceID: "x", database: nil).string("k", default: "d") == "d")
}

@Test func rateLimiterSpacesRequestsBeyondTheWindow() async throws {
    let limiter = RateLimiter(permits: 2, per: .milliseconds(200))
    let clock = ContinuousClock()
    let start = clock.now
    for _ in 0..<3 { try await limiter.acquire() }
    #expect(clock.now - start >= .milliseconds(190))
}

@Test func httpClientSetsDefaultUserAgentAndKeepsOwn() async throws {
    let seen = Locked<[String?]>([])
    let client = HTTPClient(userAgent: "Yomi") { request in
        seen.withLock { $0.append(request.value(forHTTPHeaderField: "User-Agent")) }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data("{\"ok\":true}".utf8), response)
    }
    let url = URL(string: "https://example.org/x")!
    let body = try await client.json(for: URLRequest(url: url))
    #expect(JSON.object(body)?["ok"] as? Bool == true)
    var own = URLRequest(url: url)
    own.setValue("Browser", forHTTPHeaderField: "User-Agent")
    _ = try await client.data(for: own)
    #expect(seen.withLock { $0 } == ["Yomi", "Browser"])
}

@Test func queryKeepsRepeatedNames() {
    let url = URL(string: "https://api.example.org")!
        .appending(path: "manga", query: [("includes[]", "cover_art"), ("includes[]", "author")])
    #expect(url.absoluteString.contains("includes%5B%5D=cover_art&includes%5B%5D=author")
        || url.absoluteString.contains("includes[]=cover_art&includes[]=author"))
}

@Test func iso8601ParsesDartAndAPIForms() {
    let utc = Date.iso8601("2024-05-01T10:20:30Z")
    #expect(utc == Date(timeIntervalSince1970: 1_714_558_830))
    #expect(Date.iso8601("2024-05-01T12:20:30+02:00") == utc)
    #expect(Date.iso8601("2024-05-01T10:20:30.123456") == utc?.addingTimeInterval(0.123456))
    #expect(Date.iso8601("2024-05-01") == Date(timeIntervalSince1970: 1_714_521_600))
    #expect(Date.iso8601("not a date") == nil)
}

/// A minimal lock for test captures.
final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
