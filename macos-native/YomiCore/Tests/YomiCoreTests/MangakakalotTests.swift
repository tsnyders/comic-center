import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

private func kakalot(
    _ routes: [FixtureTransport.Route], site: MangakakalotSource.Site = .mangakakalot
) -> (MangakakalotSource, FixtureTransport) {
    let transport = FixtureTransport(routes)
    return (MangakakalotSource(site: site, client: transport.client), transport)
}

@Test func mangakakalotSitesMatchAndroid() {
    let sites: [MangakakalotSource.Site] = [.mangakakalot, .natoManga]
    #expect(sites.map(\MangakakalotSource.Site.id) == ["mangakakalot_en", "natomanga_en"])
    #expect(sites.map(\MangakakalotSource.Site.isNSFW) == [true, true])
    #expect(sites.map { (site: MangakakalotSource.Site) -> String in site.baseURL.absoluteString }
        == ["https://www.mangakakalot.gg", "https://www.natomanga.com"])
}

@Test func mangakakalotImagesCarryTheSiteReferer() throws {
    // The image CDN answers 403 without the site's Referer, so covers, reader pages and
    // downloads (all built by PageDownloader.request / imageRequest) must send it.
    let page = try #require(URL(string: "https://imgs-2.2xstorage.com/the-player/64/1.webp"))
    for (site, referer) in [(MangakakalotSource.Site.mangakakalot, "https://www.mangakakalot.gg/"), (.natoManga, "https://www.natomanga.com/")] {
        let source = MangakakalotSource(site: site)
        #expect(source.imageHeaders["Referer"] == referer)
        let request = PageDownloader.request(for: page, source: source)
        #expect(request.value(forHTTPHeaderField: "Referer") == referer)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == MangaThemesiaSource.userAgent)
        #expect(source.imageRequest(for: page).value(forHTTPHeaderField: "Referer") == referer)
    }
}

@Test func mangakakalotListingsReadCards() async throws {
    let (source, transport) = kakalot([
        route("/manga-list/hot-manga", "mangakakalot/listing.html"),
        route("/manga-list/latest-manga", "mangakakalot/empty.html"),
    ])
    let popular = try await source.popular(page: 2)
    // Chapter and genre links are not titles; the repeated title is kept once.
    #expect(popular.items.map(\MangaSummary.id) == ["the-player-of-a-fallen-noble-family", "martial-peak"])
    #expect(popular.items[0].title == "The Player of a Fallen Noble Family")
    #expect(popular.items[0].url?.absoluteString == "https://www.mangakakalot.gg/manga/the-player-of-a-fallen-noble-family")
    #expect(popular.items[0].coverURL?.absoluteString == "https://img-r1.2xstorage.com/thumb/the-player-of-a-fallen-noble-family.webp")
    // Relative links resolve; data-src wins over a data: placeholder.
    #expect(popular.items[1].title == "Martial Peak")
    #expect(popular.items[1].coverURL?.absoluteString == "https://www.mangakakalot.gg/thumb/martial-peak.webp")
    #expect(popular.hasNextPage)

    let latest = try await source.latest(page: 9)
    #expect(latest.items.isEmpty && !latest.hasNextPage)
    let requests = transport.requests
    #expect(requests[0].url?.path == "/manga-list/hot-manga" && requests[0].query("page") == ["2"])
    #expect(requests[0].value(forHTTPHeaderField: "Referer") == "https://www.mangakakalot.gg/")
    #expect(requests[1].url?.path == "/manga-list/latest-manga" && requests[1].query("page") == ["9"])
}

@Test func mangakakalotSearchUsesUnderscoredPath() async throws {
    let (source, transport) = kakalot([route("/search/story/martial_peak", "mangakakalot/listing.html")], site: .natoManga)
    let page = try await source.search("  martial   peak ", page: 1, filters: [])
    #expect(page.items.count == 2)
    #expect(transport.requests.first?.url?.host == "www.natomanga.com")
    #expect(transport.requests.first?.query("page") == ["1"])
    #expect(MangakakalotSource.searchSlug("a/b c") == "a_b_c")
}

@Test func mangakakalotDetailReadsInfoBlock() async throws {
    let (source, transport) = kakalot([
        route("/manga/the-player-of-a-fallen-noble-family", "mangakakalot/detail.html"),
        route("/manga/finished-story", "mangakakalot/detail-completed.html"),
    ])
    let detail = try await source.detail(mangaID: "the-player-of-a-fallen-noble-family")
    #expect(transport.requests.first?.url?.absoluteString == "https://www.mangakakalot.gg/manga/the-player-of-a-fallen-noble-family")
    #expect(detail.title == "The Player of a Fallen Noble Family")
    #expect(detail.coverURL?.absoluteString == "https://img-r1.2xstorage.com/thumb/the-player-of-a-fallen-noble-family.webp")
    #expect(detail.url?.absoluteString == "https://www.mangakakalot.gg/manga/the-player-of-a-fallen-noble-family")
    #expect(detail.author == "Rock Hyun, Kim Jae")
    #expect(detail.genres == ["Action", "Fantasy", "Manhwa"])
    #expect(detail.status == .ongoing)
    let description = try #require(detail.description)
    #expect(description.hasPrefix("Kim Shin was born") && description.contains("\n"))

    // The table layout: lazy cover, empty author, completed.
    let done = try await source.detail(mangaID: "finished-story")
    #expect(done.title == "Finished Story")
    #expect(done.coverURL?.absoluteString == "https://img-r1.2xstorage.com/thumb/done.webp")
    #expect(done.author == nil && done.description == nil)
    #expect(done.genres == ["Romance"] && done.status == .completed)

    await #expect(throws: SourceError.self) { try await source.detail(mangaID: "a/../b") }
}

@Test func mangakakalotChaptersComeFromTheAPI() async throws {
    let (source, transport) = kakalot([route("/api/manga/the-player/chapters", "mangakakalot/chapters.json")])
    let chapters = try await source.chapters(mangaID: "the-player")
    let request = try #require(transport.requests.first)
    #expect(request.url?.path == "/api/manga/the-player/chapters" && request.query("limit") == ["-1"])
    // Rows without a slug are skipped; ascending by number; numbers may come as text.
    #expect(chapters.map(\ChapterInfo.id) == [
        "manga/the-player/chapter-1", "manga/the-player/chapter-18-5", "manga/the-player/chapter-19",
    ])
    #expect(chapters.map(\ChapterInfo.number) == [1, 18.5, 19])
    #expect(chapters[0].title == "Chapter" && chapters[0].uploadDate == nil)
    #expect(chapters[2].title == "Chapter 19: Episode 19")
    #expect(chapters[2].uploadDate == Date.iso8601("2026-12-19T05:53:49Z"))
    #expect(chapters[2].url?.absoluteString == "https://www.mangakakalot.gg/manga/the-player/chapter-19")
    #expect(chapters[2].language == "en")
}

@Test func mangakakalotChapterAPIFailureIsAnError() async throws {
    let (source, _) = kakalot([route("/api/manga/gone/chapters", "mangakakalot/chapters-failed.json")])
    // A failed answer must not look like a title without chapters.
    await #expect(throws: SourceError.self) { try await source.chapters(mangaID: "gone") }
}

@Test func mangakakalotPagesFromTheReaderScript() async throws {
    let (source, transport) = kakalot([
        route("/manga/the-player/chapter-64", "mangakakalot/chapter-script.html"),
        route("/manga/the-player/chapter-63", "mangakakalot/chapter-images.html"),
        route("/manga/the-player/chapter-62", "mangakakalot/chapter-empty.html"),
    ])
    let pages = try await source.pageURLs(chapterID: "manga/the-player/chapter-64")
    #expect(transport.requests.first?.url?.absoluteString == "https://www.mangakakalot.gg/manga/the-player/chapter-64")
    // The first CDN and both path forms; the reader's fallback image is not used.
    #expect(pages.map(\URL.absoluteString) == [
        "https://imgs-2.2xstorage.com/the-player-of-a-fallen-noble-family/64/1.webp",
        "https://imgs-2.2xstorage.com/the-player-of-a-fallen-noble-family/64/2.webp",
    ])
    // Without the script: the reader's direct images only.
    let images = try await source.pageURLs(chapterID: "manga/the-player/chapter-63")
    #expect(images.map(\URL.absoluteString) == ["https://imgs-2.2xstorage.com/a/1.jpg", "https://imgs-2.2xstorage.com/a/2.jpg"])
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "manga/the-player/chapter-62") }
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "manga/../chapter-1") }
}

@Test func mangakakalotSitesHideFromBrowseButStayFindable() {
    let registry = SourceRegistry([
        MadaraSource(site: .manhuaPlus), MangakakalotSource(site: .mangakakalot), MangakakalotSource(site: .natoManga),
    ])
    #expect(registry.browsable(showingNSFW: false).map(\.id) == ["manhuaplus_en"])
    #expect(registry.browsable(showingNSFW: true).map(\.id) == ["manhuaplus_en", "mangakakalot_en", "natomanga_en"])
    #expect(registry["mangakakalot_en"]?.isNSFW == true && registry["mangakakalot_en"]?.name == "Mangakakalot")
    #expect(registry["natomanga_en"]?.isNSFW == true && registry["natomanga_en"]?.name == "NatoManga")
}
