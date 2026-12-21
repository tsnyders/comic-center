import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

private let chromeUA =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

private func weebCentral(_ routes: [FixtureTransport.Route]) -> (WeebCentralSource, FixtureTransport) {
    let transport = FixtureTransport(routes)
    return (WeebCentralSource(client: transport.client), transport)
}

private func flame(_ routes: [FixtureTransport.Route]) -> (FlameComicsSource, FixtureTransport) {
    let transport = FixtureTransport(routes)
    return (FlameComicsSource(client: transport.client), transport)
}

/// The home page only: every Flame path ends with "", so it needs its own matcher.
private func flameHome(_ fixture: String) -> FixtureTransport.Route {
    { (request: URLRequest) in
        guard let path = request.url?.path, path.isEmpty || path == "/" else { return nil }
        return (200, [:], try Fixture.data(fixture))
    }
}

// MARK: Both sites

@Test func weebCentralAndFlameMatchAndroid() {
    let sources: [any MangaSource] = [WeebCentralSource(), FlameComicsSource()]
    #expect(sources.map { (source: any MangaSource) -> String in source.id } == ["weebcentral_en", "flamecomics_en"])
    #expect(sources.map { (source: any MangaSource) -> Bool in source.isNSFW } == [true, false])
    #expect(sources.map { (source: any MangaSource) -> String in source.baseURL.absoluteString }
        == ["https://weebcentral.com", "https://flamecomics.xyz"])
}

@Test func weebCentralAndFlameImagesCarryAndroidHeaders() throws {
    // Covers, reader pages and downloads are all built by PageDownloader.request / imageRequest.
    let page = try #require(URL(string: "https://hot.planeptune.us/manga/Solo-Leveling/0200-001.png"))
    let pairs: [(any MangaSource, String)] = [(WeebCentralSource(), "https://weebcentral.com/"), (FlameComicsSource(), "https://flamecomics.xyz/")]
    for (source, referer) in pairs {
        #expect(source.imageHeaders == ["Referer": referer, "User-Agent": chromeUA])
        let request = PageDownloader.request(for: page, source: source)
        #expect(request.value(forHTTPHeaderField: "Referer") == referer)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == chromeUA)
        #expect(source.imageRequest(for: page).value(forHTTPHeaderField: "Referer") == referer)
    }
}

@Test func weebCentralIsHiddenUntil18PlusButFlameStays() {
    let registry = SourceRegistry([WeebCentralSource(), FlameComicsSource()])
    #expect(registry.browsable(showingNSFW: false).map(\.id) == ["flamecomics_en"])
    #expect(registry.browsable(showingNSFW: true).map(\.id) == ["weebcentral_en", "flamecomics_en"])
    // Library titles from a hidden source still open.
    #expect(registry["weebcentral_en"]?.name == "WeebCentral")
}

// MARK: WeebCentral

@Test func weebCentralListingsUseSearchData() async throws {
    let (source, transport) = weebCentral([
        route("/search/data", query: "sort=Popularity", "weebcentral/search.html"),
        route("/search/data", query: "sort=Latest Updates", "weebcentral/empty.html"),
        route("/search/data", query: "sort=Best Match", "weebcentral/search.html"),
    ])
    let popular = try await source.popular(page: 3)
    #expect(popular.items.map(\MangaSummary.id) == ["01J76XYCPSY3C4BNPBRY8JMCBE", "01J76XYEJVJ5H6AXPYWS4G0CFV"])
    #expect(popular.items.map(\MangaSummary.title) == ["Solo Leveling", "Solo Leveling (Volume)"])
    #expect(popular.items[0].coverURL?.absoluteString == "https://temp.compsci88.com/cover/fallback/01J76XYCPSY3C4BNPBRY8JMCBE.jpg")
    #expect(popular.items[0].url?.absoluteString == "https://weebcentral.com/series/01J76XYCPSY3C4BNPBRY8JMCBE")
    #expect(popular.hasNextPage)

    let latest = try await source.latest(page: 1)
    #expect(latest.items.isEmpty && !latest.hasNextPage)
    _ = try await source.search("solo leveling", page: 1, filters: [])

    let requests = transport.requests
    #expect(requests[0].url?.path == "/search/data")
    #expect(requests[0].query("text") == [""] && requests[0].query("order") == ["Descending"])
    #expect(requests[0].query("limit") == ["32"] && requests[0].query("offset") == ["64"])
    #expect(requests[0].query("display_mode") == ["Full Display"])
    #expect(requests[0].value(forHTTPHeaderField: "Referer") == "https://weebcentral.com/")
    #expect(requests[1].query("sort") == ["Latest Updates"] && requests[1].query("offset") == ["0"])
    #expect(requests[2].query("text") == ["solo leveling"] && requests[2].query("sort") == ["Best Match"])
}

@Test func weebCentralDetailReadsSeriesFields() async throws {
    let (source, transport) = weebCentral([route("/series/01J76XYCPSY3C4BNPBRY8JMCBE", "weebcentral/detail.html")])
    let detail = try await source.detail(mangaID: "01J76XYCPSY3C4BNPBRY8JMCBE")
    #expect(detail.title == "Solo Leveling")
    #expect(detail.author == "GEE So-Lyung, JANG Sung-Lak, Redice Studio")
    #expect(detail.artist == nil)
    #expect(detail.genres == ["Action", "Adventure", "Fantasy", "Shounen"])
    #expect(detail.status == .completed)
    #expect(detail.description?.hasPrefix("E-class hunter Jinwoo Sung") == true)
    #expect(detail.coverURL?.absoluteString == "https://temp.compsci88.com/cover/fallback/01J76XYCPSY3C4BNPBRY8JMCBE.jpg")
    #expect(detail.url?.absoluteString == "https://weebcentral.com/series/01J76XYCPSY3C4BNPBRY8JMCBE")
    #expect(transport.requests.count == 1)

    await #expect(throws: SourceError.self) { try await source.detail(mangaID: "../admin") }
    await #expect(throws: SourceError.self) { try await source.detail(mangaID: "01j76xycpsy3c4bnpbry8jmcbe") }
}

@Test func weebCentralChaptersReadTheFullList() async throws {
    let (source, transport) = weebCentral([
        route("/series/01J76XYCPSY3C4BNPBRY8JMCBE/full-chapter-list", "weebcentral/chapters.html"),
    ])
    let chapters = try await source.chapters(mangaID: "01J76XYCPSY3C4BNPBRY8JMCBE")
    #expect(transport.requests[0].url?.path == "/series/01J76XYCPSY3C4BNPBRY8JMCBE/full-chapter-list")
    // Ascending by number; the link without a ULID is dropped.
    #expect(chapters.map(\ChapterInfo.title) == ["Chapter 0", "Volume 2", "Chapter 199", "Chapter 200"])
    #expect(chapters.map(\ChapterInfo.number) == [0, 2, 199, 200])
    #expect(chapters.map(\ChapterInfo.volume) == [nil, 2, nil, nil])
    #expect(chapters[3].id == "01J76XZ666GREP4DQDKEP1YDZG")
    #expect(chapters[3].url?.absoluteString == "https://weebcentral.com/chapters/01J76XZ666GREP4DQDKEP1YDZG")
    #expect(chapters[3].uploadDate == Date.iso8601("2024-09-07T17:04:15.717Z"))
    #expect(chapters[3].uploadDate != nil && chapters[1].uploadDate == nil)
}

@Test func weebCentralPagesReadTheLongStrip() async throws {
    let (source, transport) = weebCentral([
        route("/chapters/01J76XZ666GREP4DQDKEP1YDZG/images", "weebcentral/images.html"),
        route("/chapters/01J76XZ6614Z72ZP8CDK0PV0V3/images", "weebcentral/images-empty.html"),
    ])
    let pages = try await source.pageURLs(chapterID: "01J76XZ666GREP4DQDKEP1YDZG")
    #expect(pages.map(\URL.absoluteString) == (1...3).map { (n: Int) -> String in
        "https://hot.planeptune.us/manga/Solo-Leveling/0200-00\(n).png"
    })
    #expect(transport.requests[0].query("is_prev") == ["False"])
    #expect(transport.requests[0].query("reading_style") == ["long_strip"])
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "01J76XZ6614Z72ZP8CDK0PV0V3") }
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "bad/../id") }
}

// MARK: Flame Comics

@Test func flamePopularAndSearchPageTheBrowseList() async throws {
    let (source, transport) = flame([route("/browse", "flamecomics/browse.html")])
    let popular = try await source.popular(page: 1)
    // By popularity rank; the unranked series is last; the item without an id is dropped.
    #expect(popular.items.map(\MangaSummary.id) == ["2", "23", "154"])
    #expect(popular.items[0].title == "Omniscient Reader's Viewpoint")
    #expect(popular.items[0].url?.absoluteString == "https://flamecomics.xyz/series/2")
    let cover = try #require(popular.items[0].coverURL?.absoluteString)
    #expect(cover.hasPrefix("https://cdn.flamecomics.xyz/uploads/images/series/2/") && cover.contains("?"))
    #expect(!popular.hasNextPage)

    let search = try await source.search("  SWORD clan ", page: 1, filters: [])
    #expect(search.items.map(\MangaSummary.id) == ["154"])
    let beyond = try await source.popular(page: 2)
    #expect(beyond.items.isEmpty && !beyond.hasNextPage)
    #expect(transport.requests.allSatisfy { (request: URLRequest) -> Bool in request.url?.path == "/browse" })
    #expect(transport.requests[0].value(forHTTPHeaderField: "Referer") == "https://flamecomics.xyz/")
}

@Test func flamePagesTwentyAtATime() throws {
    let items = (1...45).map { (n: Int) -> MangaSummary in MangaSummary(id: String(n), title: String(n)) }
    let pages = (1...3).map { (n: Int) -> Page<MangaSummary> in FlameComicsSource.page(items, n) }
    #expect(pages.map { (page: Page<MangaSummary>) -> Int in page.items.count } == [20, 20, 5])
    #expect(pages.map(\Page<MangaSummary>.hasNextPage) == [true, true, false])
    #expect(pages[1].items.first?.id == "21")
}

@Test func flameLatestReadsTheHomeFeed() async throws {
    let (source, _) = flame([flameHome("flamecomics/home.html")])
    let latest = try await source.latest(page: 1)
    // The second block repeats a series; it is listed once.
    #expect(latest.items.count == 3)
    #expect(Set(latest.items.map(\MangaSummary.id)).count == 3)
    #expect(latest.items[0].id == "153" && latest.items[0].title == "Return of The Frozen Player")
    #expect(latest.items[0].coverURL?.absoluteString == "https://cdn.flamecomics.xyz/uploads/images/series/153/thumbnail.jpeg?1774616895")
    #expect(!latest.hasNextPage)
}

@Test func flameDetailAndChaptersReadSeriesProps() async throws {
    let (source, transport) = flame([route("/series/165", "flamecomics/series.html")])
    let detail = try await source.detail(mangaID: "165")
    #expect(detail.title == "30 Years Have Passed Since the Prologue")
    #expect(detail.author == "Markellaha" && detail.artist == "Studio GreenKirin")
    #expect(detail.status == .ongoing)
    #expect(detail.genres.first == "Academy" && detail.genres.contains("School Life"))
    #expect(detail.description?.hasPrefix("I 'transmigrated' into a world I've never seen.") == true)
    #expect(detail.description?.contains("<p") == false)
    #expect(detail.coverURL?.absoluteString.hasPrefix("https://cdn.flamecomics.xyz/uploads/images/series/165/") == true)

    let chapters = try await source.chapters(mangaID: "165")
    // The row without a token is dropped; ascending by number.
    #expect(chapters.map(\ChapterInfo.number) == [21, 22, 23])
    #expect(chapters[2].id == "165/c4d31542ab40ff65")
    #expect(chapters[2].title == "Chapter 23.00 - There's Always an Attack at the Academy Practical Lesson (5)")
    #expect(chapters[2].uploadDate == Date(timeIntervalSince1970: 1_793_849_382))
    #expect(chapters[2].url?.absoluteString == "https://flamecomics.xyz/series/165/c4d31542ab40ff65")
    #expect(transport.requests.map { (request: URLRequest) -> String? in request.url?.path } == ["/series/165", "/series/165"])

    await #expect(throws: SourceError.self) { try await source.detail(mangaID: "165/../admin") }
}

@Test func flamePagesComeFromTheChapterImages() async throws {
    let (source, _) = flame([
        route("/series/165/c4d31542ab40ff65", "flamecomics/chapter.html"),
        route("/series/165/missing", "flamecomics/missing.html"),
    ])
    let pages = try await source.pageURLs(chapterID: "165/c4d31542ab40ff65")
    let base = "https://cdn.flamecomics.xyz/uploads/images/series/165/c4d31542ab40ff65/"
    // Numeric key order (10 after 2), names percent-encoded, the release date as cache key.
    #expect(pages.map(\URL.absoluteString) == [
        base + "30YRS-23-00.jpg?1793849382", base + "30YRS-23-01.jpg?1793849382",
        base + "30YRS-23-02.jpg?1793849382", base + "30YRS%2023%20%2310.jpg?1793849382",
    ])
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "165/missing") }
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "165") }
}
