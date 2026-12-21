import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

// Fixtures are trimmed from www.mangatown.com pages fetched on 2026-12-21.

private let chromeUA =
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

/// Serves `fixture` for exactly `path`, with or without the trailing slash the site uses.
private func at(_ path: String, query contains: String? = nil, _ fixture: String) -> FixtureTransport.Route {
    let match = route("", query: contains, fixture)
    return { (request: URLRequest) in
        guard let url = request.url, url.path == path || url.path == path + "/" else { return nil }
        return try match(request)
    }
}

private func mangaTown(_ routes: [FixtureTransport.Route]) -> (MangaTownSource, FixtureTransport) {
    let transport = FixtureTransport(routes)
    return (MangaTownSource(client: transport.client), transport)
}

@Test func mangaTownIsAnAllAgesEnglishSource() {
    let source = MangaTownSource()
    #expect(source.id == "mangatown_en" && source.name == "MangaTown" && source.language == "en" && !source.isNSFW)
    #expect(source.baseURL.absoluteString == "https://www.mangatown.com")
    let registry = SourceRegistry([WeebCentralSource(), MangaTownSource()])
    #expect(registry.browsable(showingNSFW: false).map { (item: any MangaSource) -> String in item.id } == ["mangatown_en"])
}

@Test func mangaTownImagesCarryTheReferer() throws {
    // Both image hosts answer 403 without it.
    let page = try #require(URL(string: "https://zjcdn.mangahere.org/store/manga/176/386.0/compressed/c001.jpg"))
    let source = MangaTownSource()
    #expect(source.imageHeaders == ["Referer": "https://www.mangatown.com/", "User-Agent": chromeUA])
    let request = PageDownloader.request(for: page, source: source)
    #expect(request.value(forHTTPHeaderField: "Referer") == "https://www.mangatown.com/")
    #expect(request.value(forHTTPHeaderField: "User-Agent") == chromeUA)
    #expect(source.imageRequest(for: page).value(forHTTPHeaderField: "Referer") == "https://www.mangatown.com/")
}

@Test func mangaTownPopularReadsTheHotList() async throws {
    let (source, transport) = mangaTown([at("/hot/334.htm", "mangatown/hot-last.html"), at("/hot", "mangatown/hot.html")])
    let page = try await source.popular(page: 1)
    #expect(page.items.map { (item: MangaSummary) -> String in item.title }
        == ["Tales of Demons and Gods", "Shokugeki no Soma", "Jujutsu Kaisen"])
    let first = try #require(page.items.first)
    #expect(first.id == "tales_of_demons_and_gods_1")
    #expect(first.url?.absoluteString == "https://www.mangatown.com/manga/tales_of_demons_and_gods_1/")
    // Covers are linked over http; they load over https too.
    #expect(first.coverURL?.scheme == "https" && first.coverURL?.host == "fmcdn.mangahere.com")
    #expect(page.hasNextPage)
    #expect(transport.requests.first?.url?.absoluteString == "https://www.mangatown.com/hot/")
    #expect(transport.requests.first?.value(forHTTPHeaderField: "Referer") == "https://www.mangatown.com/")

    let last = try await source.popular(page: 334)
    #expect(last.items.count == 3 && !last.hasNextPage)
    #expect(transport.requests.last?.url?.absoluteString == "https://www.mangatown.com/hot/334.htm")
}

@Test func mangaTownLatestPagesByNumber() async throws {
    let (source, transport) = mangaTown([at("/latest/2.htm", "mangatown/latest.html"), at("/latest", "mangatown/latest.html")])
    let page = try await source.latest(page: 1)
    #expect(page.items.first?.title == "Blue Lock" && page.items.first?.id == "blue_lock_1" && page.hasNextPage)
    _ = try await source.latest(page: 2)
    #expect(transport.requests.map { (request: URLRequest) -> String in request.url?.absoluteString ?? "" }
        == ["https://www.mangatown.com/latest/", "https://www.mangatown.com/latest/2.htm"])
}

@Test func mangaTownSearchUsesWholeTitles() async throws {
    let (source, transport) = mangaTown([
        at("/search", query: "name=no such title", "mangatown/search-none.html"),
        at("/search", query: "name=tower", "mangatown/search.html"),
    ])
    let page = try await source.search(" tower ", page: 1, filters: [])
    // The card text is cut with "..."; the link's title attribute is whole.
    #expect(page.items.map { (item: MangaSummary) -> String in item.title }
        == ["I Became the Tyrant of a Defense Game", "Stuck in the Tower", "The Magic Tower Librarian"])
    #expect(page.items.first?.id == "i_became_the_tyrant_of_a_defense_game" && page.hasNextPage)
    let request = try #require(transport.requests.first)
    #expect(request.query("name") == ["tower"] && request.query("page") == ["1"])

    let none = try await source.search("no such title", page: 1, filters: [])
    #expect(none.items.isEmpty && !none.hasNextPage)
    #expect(transport.requests.last?.url?.absoluteString == "https://www.mangatown.com/search?name=no%20such%20title&page=1")
}

@Test func mangaTownDetailReadsTheInfoBlock() async throws {
    let (source, transport) = mangaTown([at("/manga/berserk", "mangatown/berserk.html")])
    let detail = try await source.detail(mangaID: "berserk")
    #expect(detail.id == "berserk" && detail.title == "Berserk")
    #expect(detail.url?.absoluteString == "https://www.mangatown.com/manga/berserk/")
    #expect(detail.coverURL?.absoluteString.hasPrefix("https://fmcdn.mangahere.com/store/manga/176/ocover.jpg") == true)
    #expect(detail.author == "MIURA Kentaro" && detail.artist == "MIURA Kentaro")
    #expect(detail.genres == ["Seinen", "Action", "Adventure", "Fantasy", "Horror", "Mature", "Romance", "Supernatural", "Tragedy"])
    #expect(detail.status == .ongoing)
    let description = try #require(detail.description)
    #expect(description.hasPrefix("Gats, known as the Black Swordsman"))
    #expect(description.hasSuffix("Definitely not for the weak hearted.") && !description.contains("HIDE"))
    #expect(transport.requests.first?.url?.absoluteString == "https://www.mangatown.com/manga/berserk/")
}

@Test func mangaTownChaptersComeOldestFirst() async throws {
    let (source, _) = mangaTown([at("/manga/berserk", "mangatown/berserk.html"), at("/manga/blue_lock_1", "mangatown/blue_lock_1.html")])
    let chapters = try await source.chapters(mangaID: "berserk")
    // The status line's "coming soon" link to c387 is not a chapter.
    #expect(chapters.map { (chapter: ChapterInfo) -> String in chapter.id }
        == ["berserk/c001", "berserk/c360", "berserk/c385", "berserk/c386"])
    #expect(chapters.map { (chapter: ChapterInfo) -> Double? in chapter.number } == [1, 360, 385, 386])
    #expect(chapters[1].title == "Berserk 360: Cherry Tree Garden" && chapters[3].title == "Berserk 386")
    #expect(chapters[3].url?.absoluteString == "https://www.mangatown.com/manga/berserk/c386/")
    #expect(chapters[3].uploadDate == Date(timeIntervalSince1970: 1_783_641_600)) // Jul 10, 2026 UTC
    #expect(chapters.allSatisfy { (chapter: ChapterInfo) -> Bool in chapter.language == "en" && chapter.volume == nil })

    // Recent chapters read "Today Dec 21,2026" beside a "new" badge, which is not a chapter name.
    let blue = try await source.chapters(mangaID: "blue_lock_1")
    #expect(blue.last?.title == "Blue Lock 372" && blue.last?.uploadDate == Date(timeIntervalSince1970: 1_797_811_200))
}

@Test func mangaTownChapterDatesAndIDs() throws {
    #expect(MangaTownSource.date("Aug 24,2016") == Date(timeIntervalSince1970: 1_471_996_800))
    #expect(MangaTownSource.date("Yesterday Dec 20,2026") == Date(timeIntervalSince1970: 1_797_724_800))
    #expect(MangaTownSource.date("") == nil)
    #expect(try MangaTownSource.path(chapter: "berserk/c386") == "/manga/berserk/c386/")
    #expect(try MangaTownSource.path(chapter: "x/v01/c001.5") == "/manga/x/v01/c001.5/")
    for id in ["", "berserk/", "../c1", "berserk/c386/2.html", "berserk/c1?x", "a b/c1"] {
        #expect(throws: SourceError.self) { try MangaTownSource.path(chapter: id) }
    }
    for id in ["", "a/b", "..", "berserk?x"] {
        #expect(throws: SourceError.self) { try MangaTownSource.path(manga: id) }
    }
}

@Test func mangaTownPagesLoadEveryPageView() async throws {
    let (source, transport) = mangaTown([
        at("/manga/berserk/c386/2.html", "mangatown/berserk-c386-2.html"),
        at("/manga/berserk/c386/3.html", "mangatown/berserk-c386-3.html"),
        at("/manga/berserk/c386", "mangatown/berserk-c386.html"),
    ])
    let pages = try await source.pageURLs(chapterID: "berserk/c386")
    // The picker's "featured.html" entry is an ad page, not part of the chapter.
    #expect(pages.map { (url: URL) -> String in url.absoluteString } == [
        "https://zjcdn.mangahere.org/store/manga/176/386.0/compressed/c001.jpg",
        "https://zjcdn.mangahere.org/store/manga/176/386.0/compressed/c002.jpg",
        "https://zjcdn.mangahere.org/store/manga/176/386.0/compressed/c003.jpg",
    ])
    #expect(transport.requests.count == 3)
    #expect(!transport.requests.contains { (request: URLRequest) -> Bool in request.url?.path.contains("featured") == true })
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "../etc") }
}

@Test func mangaTownPagesFailWithoutImages() async throws {
    let (source, _) = mangaTown([at("/manga/berserk/c386", "mangatown/search-none.html")])
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "berserk/c386") }
}
