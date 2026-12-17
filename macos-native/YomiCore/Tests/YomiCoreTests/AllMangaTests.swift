import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

/// Answers `capture` from a script of JSON payloads and records each call.
final class ScriptedBrowser: BrowserFetching, @unchecked Sendable {
    struct Call { let url: URL; let hook: String; let channel: String; let afterLoad: String?; let interactive: Bool }
    let userAgent = "AllMangaTestBrowser/1.0"
    private let calls = Locked<[Call]>([])
    private let script: Locked<[[String: Any]]>

    init(_ payloads: [[String: Any]]) { script = Locked(payloads) }

    var captured: [Call] { calls.withLock { $0 } }

    func capture(
        url: URL, hookScript: String, channel: String, afterLoadScript: String?,
        timeout: Duration, interactive: Bool
    ) async throws -> Data {
        calls.withLock {
            $0.append(Call(url: url, hook: hookScript, channel: channel, afterLoad: afterLoadScript, interactive: interactive))
        }
        guard let next = script.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) else { throw BrowserError.timedOut }
        return try JSONSerialization.data(withJSONObject: next)
    }

    func clearance(for url: URL, timeout: Duration, interactive: Bool) async throws -> String? { nil }
}

private func allManga(_ fixture: String, browser: (any BrowserFetching)? = nil) -> (AllMangaSource, FixtureTransport) {
    let transport = FixtureTransport([route("/api", "allmanga/\(fixture).json")])
    return (AllMangaSource(client: transport.client, browser: browser), transport)
}

private func variables(_ request: URLRequest?) throws -> [String: Any] {
    let body = try #require(request?.httpBody)
    let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    return try #require(json["variables"] as? [String: Any])
}

@Test func allMangaPopularUsesQueryPopular() async throws {
    let (source, transport) = allManga("popular")
    let page = try await source.popular(page: 2)
    #expect(page.items.count == 3)
    #expect(page.items[0].id == "JJHbe9N2pe94w7t2S")
    #expect(page.items[0].coverURL?.absoluteString
        == "https://s4.anilist.co/file/anilistcdn/media/manga/cover/medium/b197224-Pvwfb85Sswpl.jpg")
    #expect(page.items[1].title == "The Exiled Heavy Knight Knows How to Game the System")
    let request = try #require(transport.requests.first)
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Origin") == "https://allmanga.to")
    let vars = try variables(request)
    #expect(vars["type"] as? String == "manga")
    #expect(vars["size"] as? Int == 26)
    #expect(vars["page"] as? Int == 2)
    #expect(vars["dateRange"] as? Int == 7)
}

@Test func allMangaLatestBuildsRelativeCovers() async throws {
    let (source, transport) = allManga("latest")
    let page = try await source.latest(page: 3)
    #expect(page.items.count == 3)
    #expect(page.items[0].title == "Super Robot Wars Tribute")
    #expect(page.items[0].coverURL?.absoluteString
        == "https://wp.youtube-anime.com/aln.youtube-anime.com/mcovers/m_tbs/6aaf5a5671e36839afe800e3/001.webp?w=250")
    let vars = try variables(transport.requests.first)
    #expect(vars["page"] as? Int == 3)
    #expect(vars["countryOrigin"] as? String == "ALL")
    #expect((vars["search"] as? [String: Any])?["sortBy"] as? String == "Recent")
}

@Test func allMangaSearchMapsFilters() async throws {
    let (source, transport) = allManga("search")
    let page = try await source.search("One Piece", page: 2, filters: [
        .select(SelectFilter(name: "Country origin", options: ["All", "Japan"], values: ["ALL", "JP"], selectedIndex: 1)),
        .group(GroupFilter(name: "Content", items: [TriStateFilter(name: "Show adult", value: "allowAdult", state: .include)])),
    ])
    #expect(page.items[0].id == "ex9vXC6gWYY9bGkSo")
    #expect(page.items[1].coverURL == nil)
    let vars = try variables(transport.requests.first)
    #expect(vars["countryOrigin"] as? String == "JP")
    let search = try #require(vars["search"] as? [String: Any])
    #expect(search["query"] as? String == "One Piece")
    #expect(search["allowAdult"] as? Bool == true)
    #expect(search["allowUnknown"] as? Bool == false)
}

@Test func allMangaDetailAndChapters() async throws {
    let (source, _) = allManga("detail")
    let detail = try await source.detail(mangaID: "ex9vXC6gWYY9bGkSo")
    #expect(detail.title == "One Piece")
    #expect(detail.author == "Oda Eiichiro")
    #expect(detail.status == .ongoing)
    #expect(detail.genres.contains("Shounen"))
    #expect(detail.url?.absoluteString == "https://allmanga.to/manga/ex9vXC6gWYY9bGkSo")

    let chapters = try await source.chapters(mangaID: "ex9vXC6gWYY9bGkSo")
    #expect(chapters.map(\.number) == [1193, 1192, 1191, 1072.2])
    #expect(chapters[0].id == "ex9vXC6gWYY9bGkSo|1193")
    #expect(chapters[3].id == "ex9vXC6gWYY9bGkSo|1072.2")
    #expect(chapters[0].url?.absoluteString == "https://allmanga.to/manga/ex9vXC6gWYY9bGkSo/chapter-1193-sub")
}

@Test func allMangaPagesComeFromTheBrowserCapture() async throws {
    let payload = try #require(JSONSerialization.jsonObject(with: Fixture.data("allmanga/pages.json")) as? [String: Any])
    let browser = ScriptedBrowser([payload])
    let (source, _) = allManga("detail", browser: browser)
    let pages = try await source.pageURLs(chapterID: "ex9vXC6gWYY9bGkSo|1193")
    #expect(pages.map(\.absoluteString) == [
        "https://ytimgf.youtube-anime.com/manga/ex9vXC6gWYY9bGkSo/1193/001.webp",
        "https://ytimgf.youtube-anime.com/manga/ex9vXC6gWYY9bGkSo/1193/002.webp",
        "https://images.example.test/page-003.webp",
    ])
    #expect(source.imageHeaders["User-Agent"] == "AllMangaTestBrowser/1.0")
    let call = try #require(browser.captured.first)
    #expect(call.url.absoluteString == "https://mkissa.to/manga/ex9vXC6gWYY9bGkSo")
    #expect(call.channel == "yomiAllManga")
    #expect(call.interactive)
    #expect(call.afterLoad?.contains(#""\/manga\/ex9vXC6gWYY9bGkSo\/chapter-1193-sub""#) == true
        || call.afterLoad?.contains(#""/manga/ex9vXC6gWYY9bGkSo/chapter-1193-sub""#) == true)
    #expect(call.afterLoad?.contains("document.querySelector('[data-href]')") == true)
    #expect(call.hook.contains("Response.prototype.json"))
    #expect(call.hook.contains("data.chapterPages"))
}

@Test func allMangaRetriesOnceAfterGraphQLError() async throws {
    let browser = ScriptedBrowser([
        ["errors": [["message": "AA_CRYPTO_MISSING"]]],
        ["chapterPages": ["edges": [["serverUrl": "images.example.test/", "pictureUrlHead": "https://old.example.test/",
                                     "pictureUrls": [["url": "/manga/example/1072.2/001.webp"]]]]]],
    ])
    let (source, _) = allManga("detail", browser: browser)
    let pages = try await source.pageURLs(chapterID: "x|1072.2")
    #expect(pages.map(\.absoluteString) == ["https://images.example.test/manga/example/1072.2/001.webp"])
    #expect(browser.captured.count == 2)
}

@Test func allMangaPageURLShapes() {
    #expect(AllMangaSource.pageURL(head: nil, path: "/manga/example/001.webp")?.absoluteString
        == "https://ytimgf.youtube-anime.com/manga/example/001.webp")
    #expect(AllMangaSource.pageURL(head: nil, path: "//images.example.test/002.webp")?.absoluteString
        == "https://images.example.test/002.webp")
    #expect(AllMangaSource.pageURL(head: "//cdn.example.test//", path: "a.webp")?.absoluteString
        == "https://cdn.example.test/a.webp")
}

@Test func allMangaPagesNeedABrowserAndAValidID() async {
    let (source, _) = allManga("detail")
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "no-separator") }
    await #expect(throws: BrowserError.unavailable) { try await source.pageURLs(chapterID: "a|1") }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["YOMI_LIVE_TESTS"] == "1"))
func allMangaLive() async throws {
    let source = AllMangaSource()
    let first = try #require(try await source.popular(page: 1).items.first)
    #expect(try await !source.chapters(mangaID: first.id).isEmpty)
}
