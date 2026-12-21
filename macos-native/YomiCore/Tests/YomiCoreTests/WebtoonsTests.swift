import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

private let chromeUA =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

private func webtoons(_ routes: [FixtureTransport.Route]) -> (WebtoonsSource, FixtureTransport) {
    let transport = FixtureTransport(routes)
    return (WebtoonsSource(client: transport.client), transport)
}

@Test func webtoonsMatchesAndroid() {
    let source = WebtoonsSource()
    #expect(source.id == "webtoons_en" && source.name == "WEBTOON" && !source.isNSFW)
    #expect(source.baseURL.absoluteString == "https://www.webtoons.com")
}

@Test func webtoonsImagesCarryTheReferer() throws {
    // The pstatic CDN answers 403 without it; covers, the reader and downloads all use these.
    let page = try #require(URL(string: "https://webtoon-phinf.pstatic.net/20261027_226/x_0001.jpg?type=q90"))
    let source = WebtoonsSource()
    #expect(source.imageHeaders == ["Referer": "https://www.webtoons.com", "User-Agent": chromeUA])
    let request = PageDownloader.request(for: page, source: source)
    #expect(request.value(forHTTPHeaderField: "Referer") == "https://www.webtoons.com")
    #expect(request.value(forHTTPHeaderField: "User-Agent") == chromeUA)
    #expect(source.imageRequest(for: page).value(forHTTPHeaderField: "Referer") == "https://www.webtoons.com")
}

@Test func webtoonsStaysVisibleWithout18Plus() {
    let registry = SourceRegistry([WeebCentralSource(), WebtoonsSource()])
    #expect(registry.browsable(showingNSFW: false).map(\.id) == ["webtoons_en"])
    #expect(registry["webtoons_en"]?.name == "WEBTOON")
}

@Test func webtoonTitlesOpenInVerticalMode() {
    #expect(MangaRecord(sourceID: "webtoons_en", sourceMangaID: "webtoon/7777", title: "Superfish").effectiveReadingMode == .vertical)
    #expect(MangaRecord(sourceID: "webtoons_en", sourceMangaID: "webtoon/7777", title: "S").effectiveReadingMode(preferred: .leftToRight) == .leftToRight)
    #expect(MangaRecord(sourceID: "flamecomics_en", sourceMangaID: "1", title: "F").effectiveReadingMode == .rightToLeft)
}

@Test func webtoonsPopularReadsTheRanking() async throws {
    let (source, transport) = webtoons([route("/en/ranking/popular", "webtoons/ranking.html")])
    let page = try await source.popular(page: 1)
    // The repeated Superfish card and the notice link are dropped; the Canvas card keeps its kind.
    #expect(page.items.map { (item: MangaSummary) -> String in item.id } == ["webtoon/7777", "webtoon/6202", "webtoon/679", "canvas/123456"])
    #expect(page.items.map { (item: MangaSummary) -> String in item.title } == ["Superfish", "Osora", "unOrdinary", "A Canvas Story"])
    #expect(page.items.first?.url?.absoluteString == "https://www.webtoons.com/en/supernatural/superfish/list?title_no=7777")
    #expect(page.items.first?.coverURL?.host == "webtoon-phinf.pstatic.net")
    #expect(page.items.last?.coverURL?.absoluteString == "https://webtoon-phinf.pstatic.net/canvas/thumb.jpg")
    #expect(!page.hasNextPage)
    let request = try #require(transport.requests.first)
    #expect(request.value(forHTTPHeaderField: "Referer") == "https://www.webtoons.com")
    #expect(try await source.popular(page: 2).items.isEmpty)
}

@Test func webtoonsLatestIsTodaysOriginalsByUpdate() async throws {
    let (source, transport) = webtoons([route("/en/originals/" + WebtoonsSource.weekday(Date()), query: "sortOrder=UPDATE", "webtoons/ranking.html")])
    #expect(try await source.latest(page: 1).items.count == 4)
    #expect(transport.requests.first?.query("sortOrder") == ["UPDATE"])

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    let days = (0..<7).map { (offset: Int) -> String in
        WebtoonsSource.weekday(Date(timeIntervalSince1970: 1_797_206_400 + Double(offset) * 86_400), calendar: calendar)
    }
    // 2026-12-14 was a Monday.
    #expect(days == ["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"])
}

@Test func webtoonsSearchPagesUntilEmpty() async throws {
    let (source, transport) = webtoons([
        route("/en/search/originals", query: "page=1", "webtoons/search.html"),
        route("/en/search/originals", query: "page=2", "webtoons/search-empty.html"),
    ])
    let first = try await source.search("tower", page: 1, filters: [])
    #expect(first.items.map { (item: MangaSummary) -> String in item.id } == ["webtoon/9701", "webtoon/6417"])
    #expect(first.items.first?.title == "A Wimp’s Tower Strategy Guide")
    #expect(first.hasNextPage)
    let second = try await source.search("tower", page: 2, filters: [])
    #expect(second.items.isEmpty && !second.hasNextPage)
    #expect(transport.requests.first?.query("keyword") == ["tower"])
}

@Test func webtoonsDetailReadsTheSeriesPage() async throws {
    let (source, transport) = webtoons([route("/episodeList", query: "titleNo=7777", "webtoons/detail.html")])
    let detail = try await source.detail(mangaID: "webtoon/7777")
    #expect(detail.title == "Superfish")
    #expect(detail.author == "Peglo")
    #expect(detail.genres == ["Supernatural"])
    #expect(detail.status == .ongoing)
    #expect(detail.description?.hasPrefix("DJ just wants a simple life") == true)
    #expect(detail.coverURL?.host == "swebtoon-phinf.pstatic.net")
    #expect(transport.requests.first?.url?.path == "/episodeList")

    let (canvas, canvasTransport) = webtoons([route("/challenge/episodeList", query: "titleNo=123456", "webtoons/detail.html")])
    _ = try await canvas.detail(mangaID: "canvas/123456")
    #expect(canvasTransport.requests.first?.url?.path == "/challenge/episodeList")
}

@Test func webtoonsChaptersComeFromTheEpisodeAPI() async throws {
    let (source, transport) = webtoons([route("/api/v1/webtoon/7777/episodes", "webtoons/episodes.json")])
    let chapters = try await source.chapters(mangaID: "webtoon/7777")
    // Oldest first; the episode without a viewer link (app only) is left out.
    #expect(chapters.map { (chapter: ChapterInfo) -> Double? in chapter.number } == [1, 2, 42])
    #expect(chapters.first?.id == "en/supernatural/superfish/episode-1/viewer?title_no=7777&episode_no=1")
    #expect(chapters.first?.url?.absoluteString
        == "https://www.webtoons.com/en/supernatural/superfish/episode-1/viewer?title_no=7777&episode_no=1")
    #expect(chapters.last?.title == "Episode 42 & the \"Witch\"")
    #expect(chapters.first?.uploadDate == Date(timeIntervalSince1970: 1_764_032_401))
    let request = try #require(transport.requests.first)
    #expect(request.url?.host == "m.webtoons.com")
    #expect(request.query("pageSize") == ["99999"])
    #expect(request.query("readingLanguageCode").isEmpty)

    let (canvas, canvasTransport) = webtoons([route("/api/v1/canvas/123456/episodes", "webtoons/episodes.json")])
    _ = try await canvas.chapters(mangaID: "canvas/123456")
    #expect(canvasTransport.requests.first?.query("readingLanguageCode") == ["en"])

    let (missing, _) = webtoons([route("/episodes", "webtoons/episodes-missing.json")])
    await #expect(throws: SourceError.self) { try await missing.chapters(mangaID: "webtoon/7777") }
}

@Test func webtoonsPagesReadTheViewer() async throws {
    let id = "en/supernatural/superfish/episode-42/viewer?title_no=7777&episode_no=42"
    let (source, transport) = webtoons([route("/episode-42/viewer", query: "episode_no=42", "webtoons/viewer.html")])
    let pages = try await source.pageURLs(chapterID: id)
    // data-url is the page (src can be a placeholder); thumbnails outside #_imageList are skipped.
    #expect(pages.count == 3)
    #expect(pages.map { (url: URL) -> String in String(url.lastPathComponent.suffix(8)) } == ["0001.jpg", "0002.jpg", "0003.jpg"])
    #expect(transport.requests.first?.url?.absoluteString == "https://www.webtoons.com/" + id)

    let (empty, _) = webtoons([route("/viewer", "webtoons/viewer-empty.html")])
    await #expect(throws: SourceError.self) { try await empty.pageURLs(chapterID: id) }
}

@Test func webtoonsRejectsForeignIDs() async throws {
    let (source, transport) = webtoons([])
    for id in ["../x", "webtoon/abc", "webtoon/1/../2", "manga/1", "webtoon/"] {
        await #expect(throws: SourceError.self) { try await source.detail(mangaID: id) }
        await #expect(throws: SourceError.self) { try await source.chapters(mangaID: id) }
    }
    for id in ["en/../../evil/viewer?a=1", "//evil.com/viewer?a=1", "en/x/viewer", "en/x/list?title_no=1", "https://evil.com/viewer?a=1", "en/x/viewer?a=1#b"] {
        await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: id) }
    }
    #expect(transport.requests.isEmpty)
}
