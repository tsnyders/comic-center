import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

private func madara(_ routes: [FixtureTransport.Route], site: MadaraSource.Site = .manhuaPlus) -> (MadaraSource, FixtureTransport) {
    let transport = FixtureTransport(routes)
    var source = MadaraSource(site: site, client: transport.client)
    source.now = { Date(timeIntervalSince1970: 1_797_589_800) }
    return (source, transport)
}

/// Serves a fixture for the site root, where WordPress answers searches.
private func root(_ fixture: String) -> FixtureTransport.Route {
    { (request: URLRequest) in
        guard let path = request.url?.path, path.isEmpty || path == "/" else { return nil }
        return (200, [:], try Fixture.data(fixture))
    }
}

/// Answers POSTs to a path suffix only.
private func posted(_ suffix: String, _ fixture: String) -> FixtureTransport.Route {
    { (request: URLRequest) in
        guard request.httpMethod == "POST", request.url?.path.hasSuffix(suffix) == true else { return nil }
        return (200, [:], try Fixture.data(fixture))
    }
}

private func form(_ request: URLRequest?) -> [String: String] {
    var components = URLComponents()
    components.percentEncodedQuery = request?.httpBody.map { (body: Data) -> String in String(decoding: body, as: UTF8.self) }
    var fields: [String: String] = [:]
    for item in components.queryItems ?? [] { fields[item.name] = item.value ?? "" }
    return fields
}

@Test func madaraSitesMatchAndroid() {
    let sites: [MadaraSource.Site] = [.manhuaPlus, .manhwaTop, .toonily]
    #expect(sites.map(\MadaraSource.Site.id) == ["manhuaplus_en", "manhwatop_en", "toonily_en"])
    #expect(sites.map(\MadaraSource.Site.isNSFW) == [false, true, true])
    #expect(sites.map { (site: MadaraSource.Site) -> String in site.baseURL.absoluteString }
        == ["https://manhuaplus.com", "https://manhwatop.com", "https://toonily.com"])
    #expect(MadaraSource.Site.toonily.cataloguePath == "/serie/" && MadaraSource.Site.toonily.genrePath == "/genre/")
    #expect(MadaraSource(site: .manhuaPlus).imageHeaders == ["Referer": "https://manhuaplus.com/"])
}

@Test func madaraListingsReadCatalogueCards() async throws {
    let (source, transport) = madara([
        route("/manga", "manhuaplus/catalogue.html"), route("/manga/page/2", "manhuaplus/catalogue.html"),
        route("/manga-genre/action/page/2", "manhuaplus/catalogue.html"),
    ])
    let popular = try await source.popular(page: 1)
    // The repeated card and the card without a title are dropped.
    #expect(popular.items.map(\MangaSummary.id) == ["manga/martial-peak", "manga/myriad-realms-gatekeeper"])
    #expect(popular.items[0].title == "Martial Peak")
    #expect(popular.items[0].url?.absoluteString == "https://manhuaplus.com/manga/martial-peak/")
    // The lazy cover comes from data-src, not the placeholder.
    #expect(popular.items[0].coverURL?.absoluteString == "https://manhuaplus.com/wp-content/uploads/2020/07/thumbbbbb-175x238.jpg")
    // Relative links resolve against the site; inner spaces collapse.
    #expect(popular.items[1].title == "Myriad Realms Gatekeeper")
    #expect(popular.items[1].coverURL?.absoluteString == "https://manhuaplus.com/wp-content/uploads/2024/03/gatekeeper-175x238.webp")
    #expect(popular.hasNextPage)

    _ = try await source.latest(page: 2)
    _ = try await source.byGenre(GenreOption(id: "/manga-genre/action/", name: "Action"), page: 2)
    let requests = transport.requests
    #expect(requests[0].url?.path == "/manga" && requests[0].query("m_orderby") == ["views"])
    #expect(requests[0].value(forHTTPHeaderField: "Referer") == "https://manhuaplus.com/")
    #expect(requests[1].url?.absoluteString.hasPrefix("https://manhuaplus.com/manga/page/2/?") == true)
    #expect(requests[1].query("m_orderby") == ["latest"])
    #expect(requests[2].url?.absoluteString.hasPrefix("https://manhuaplus.com/manga-genre/action/page/2/?") == true)
    #expect(requests[2].query("m_orderby") == ["views"])
}

@Test func madaraToonilyUsesItsCataloguePath() async throws {
    let (source, transport) = madara([route("/serie/page/3", "manhuaplus/catalogue.html")], site: .toonily)
    _ = try await source.popular(page: 3)
    #expect(transport.requests.first?.url?.absoluteString.hasPrefix("https://toonily.com/serie/page/3/?") == true)
}

@Test func madaraPagedPaths() {
    #expect(MadaraSource.paged("/manga/", 1) == "manga/")
    #expect(MadaraSource.paged("/manga/", 3) == "manga/page/3/")
    #expect(MadaraSource.paged("/", 1) == "")
    #expect(MadaraSource.paged("/", 2) == "page/2/")
}

@Test func madaraSearchReadsResultRows() async throws {
    let (source, transport) = madara([root("manhuaplus/search.html")])
    let page = try await source.search("martial god", page: 1, filters: [])
    #expect(page.items.map(\MangaSummary.id) == ["manga/martial-god-chat-group", "manga/martial-peak"])
    #expect(page.items[0].coverURL?.absoluteString == "https://manhuaplus.com/wp-content/uploads/2022/03/Chat_grp-193x278.jpg")
    // data-lazy-src wins over a data: placeholder.
    #expect(page.items[1].coverURL?.absoluteString == "https://manhuaplus.com/wp-content/uploads/2020/07/thumbbbbb-193x278.jpg")
    #expect(!page.hasNextPage)
    let request = try #require(transport.requests.first)
    #expect(request.query("s") == ["martial god"] && request.query("post_type") == ["wp-manga"])
}

@Test func madaraGenresComeFromCatalogueLinks() async throws {
    let (source, _) = madara([route("/manga", "manhuaplus/catalogue.html")])
    // Counts and the "Top " prefix are stripped; repeats, the index link and other hosts are skipped.
    #expect(try await source.genres() == [
        GenreOption(id: "/manga-genre/action/", name: "Action"),
        GenreOption(id: "/manga-genre/martial-arts/", name: "Martial Arts"),
    ])
}

@Test func madaraDetailReadsTitlePage() async throws {
    let (source, transport) = madara([route("/manga/martial-peak", "manhuaplus/detail.html")])
    let detail = try await source.detail(mangaID: "manga/martial-peak")
    #expect(transport.requests.first?.url?.absoluteString == "https://manhuaplus.com/manga/martial-peak/")
    #expect(detail.title == "Martial Peak")
    #expect(detail.coverURL?.absoluteString == "https://manhuaplus.com/wp-content/uploads/2020/07/thumbbbbb-193x278.jpg")
    #expect(detail.url?.absoluteString == "https://manhuaplus.com/manga/martial-peak/")
    #expect(detail.author == "Momo (Ii)" && detail.artist == "Pikapi")
    #expect(detail.genres == ["Action", "Adventure", "Martial Arts"])
    #expect(detail.status == .ongoing)
    let description = try #require(detail.description)
    #expect(description.hasPrefix("The journey to the martial peak"))
    #expect(description.contains("\n") && description.contains("Yang Kai"))
}

@Test func madaraChaptersOnTheTitlePage() async throws {
    let (source, transport) = madara([route("/manga/martial-peak", "manhuaplus/detail.html")])
    let chapters = try await source.chapters(mangaID: "manga/martial-peak")
    #expect(transport.requests.count == 1)
    // The "#" locked row and the repeated row are skipped; ascending by number.
    #expect(chapters.map(\ChapterInfo.id) == [
        "manga/martial-peak/ch-3860", "manga/martial-peak/chapter-3861-5", "manga/martial-peak/chapter-3862",
    ])
    #expect(chapters.map(\ChapterInfo.number) == [3860, 3861.5, 3862])
    #expect(chapters[0].title == "Side story" && chapters[1].title == "Chapter 3861.5 - Extra")
    #expect(chapters[2].url?.absoluteString == "https://manhuaplus.com/manga/martial-peak/chapter-3862/")
    #expect(chapters[2].language == "en")
    let calendar = Calendar(identifier: .gregorian)
    let parts = try #require(chapters[2].uploadDate).description
    #expect(parts.hasPrefix("2025-12-2"))
    #expect(chapters[0].uploadDate.map { (date: Date) -> Int in calendar.component(.year, from: date) } == 2025)
    // "3 hours ago" sits in the new tag's title.
    #expect(chapters[1].uploadDate == Date(timeIntervalSince1970: 1_797_589_800 - 3 * 3600))
}

@Test func madaraChaptersFallBackToAdminAjax() async throws {
    let (source, transport) = madara([
        posted("/ajax/chapters", "manhuaplus/empty.html"),
        posted("/wp-admin/admin-ajax.php", "manhuaplus/chapters-ajax.html"),
        route("/manga/deferred-title", "manhuaplus/detail-deferred.html"),
    ])
    let chapters = try await source.chapters(mangaID: "manga/deferred-title")
    #expect(chapters.map(\ChapterInfo.id) == ["manga/deferred-title/chapter-1", "manga/deferred-title/chapter-2"])
    let requests = transport.requests
    #expect(requests.count == 3)
    #expect(requests[1].httpMethod == "POST")
    #expect(requests[1].url?.absoluteString == "https://manhuaplus.com/manga/deferred-title/ajax/chapters/")
    #expect(requests[1].value(forHTTPHeaderField: "X-Requested-With") == "XMLHttpRequest")
    #expect(requests[2].httpMethod == "POST")
    #expect(requests[2].url?.path == "/wp-admin/admin-ajax.php")
    #expect(form(requests[2]) == ["action": "manga_get_chapters", "manga": "4242"])
}

@Test func madaraChaptersUseTheAjaxEndpointFirst() async throws {
    let (source, transport) = madara([
        posted("/ajax/chapters", "manhuaplus/chapters-ajax.html"),
        route("/manga/deferred-title", "manhuaplus/detail-deferred.html"),
    ])
    let chapters = try await source.chapters(mangaID: "manga/deferred-title")
    #expect(chapters.count == 2)
    #expect(transport.requests.count == 2, "admin-ajax is not asked once the first endpoint answers")
}

@Test func madaraChapterNumbers() {
    #expect(MadaraSource.number("Chapter 12") == 12)
    #expect(MadaraSource.number("Ch. 7.5") == 7.5)
    #expect(MadaraSource.number("manga/x/chapter-12-5") == 12.5)
    #expect(MadaraSource.number("CHAPTER-3") == 3)
    #expect(MadaraSource.number("Prologue") == nil)
}

@Test func madaraPagesReadTheReadingContent() async throws {
    let (source, transport) = madara([
        route("/manga/martial-peak/chapter-3862", "manhuaplus/chapter.html"),
        route("/manga/martial-peak/chapter-1", "manhuaplus/chapter-empty.html"),
    ])
    let pages = try await source.pageURLs(chapterID: "manga/martial-peak/chapter-3862")
    // The ad outside .reading-content is skipped; data-src is trimmed and wins over the placeholder.
    #expect(pages.map(\URL.absoluteString) == [
        "https://cdn.manhuaplus.com/2025/12/22/RFBlEg.jpg",
        "https://cdn.manhuaplus.com/2025/12/22/RFBKuT.jpg",
        "https://cdn.manhuaplus.com/2025/12/22/RFBi9y.jpg",
    ])
    #expect(transport.requests.first?.url?.absoluteString == "https://manhuaplus.com/manga/martial-peak/chapter-3862/")
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "manga/martial-peak/chapter-1") }
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "../etc") }
}

@Test func madaraAdultSitesHideFromBrowseButStayFindable() {
    let registry = SourceRegistry([
        MadaraSource(site: .manhuaPlus), MadaraSource(site: .manhwaTop), MadaraSource(site: .toonily),
    ])
    #expect(registry.browsable(showingNSFW: false).map(\.id) == ["manhuaplus_en"])
    #expect(registry.browsable(showingNSFW: true).map(\.id) == ["manhuaplus_en", "manhwatop_en", "toonily_en"])
    #expect(registry["manhwatop_en"]?.isNSFW == true)
    #expect(registry["toonily_en"]?.isNSFW == true)
    #expect(registry["toonily_en"]?.name == "Toonily")
    #expect(registry["manhuaplus_en"]?.isNSFW == false)
}
