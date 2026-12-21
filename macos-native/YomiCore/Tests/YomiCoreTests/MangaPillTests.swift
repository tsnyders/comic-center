import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

private func pill(_ routes: [FixtureTransport.Route]) -> (MangaPillSource, FixtureTransport) {
    let transport = FixtureTransport(routes)
    return (MangaPillSource(client: transport.client), transport)
}

/// Serves the home page fixture for "https://mangapill.com/".
private let home: FixtureTransport.Route = { request in
    guard let path = request.url?.path, path.isEmpty || path == "/" else { return nil }
    return (200, [:], try Fixture.data("mangapill/home.html"))
}

@Test func mangaPillPopularReadsHomePage() async throws {
    let (source, transport) = pill([home])
    let page = try await source.popular(page: 1)
    #expect(page.items.map(\.id).prefix(3) == ["1/berserk", "2/one-piece", "8/kingdom"])
    #expect(page.items[0].title == "Berserk")
    #expect(page.items[0].coverURL?.absoluteString == "https://cdn.readdetectiveconan.com/file/mangapill/i/1.jpeg")
    #expect(page.items[0].url?.absoluteString == "https://mangapill.com/manga/1/berserk")
    #expect(page.items.contains { $0.id == "10598/manga-de-wakaru-cpu" && $0.coverURL != nil })
    #expect(!page.hasNextPage)
    #expect(try await source.popular(page: 2).items.isEmpty)
    #expect(transport.requests.count == 1)
}

@Test func mangaPillLatestAndSearch() async throws {
    let (source, transport) = pill([
        route("/chapters", "mangapill/latest.html"),
        route("/search", query: "q=", "mangapill/search.html"),
        route("/search", "mangapill/genres.html"),
    ])
    let latest = try await source.latest(page: 2)
    #expect(latest.items.count == 3)
    #expect(latest.items[0].id == "9585/teikoku-ichi-no-akujo-ni-dekiai-ga-tomarimasen")
    #expect(latest.items[0].title == "Teikoku-ichi no Akujo ni Dekiai ga Tomarimasen!")
    #expect(latest.items.allSatisfy { $0.coverURL != nil })
    #expect(transport.requests.last?.query("page") == ["2"])

    let found = try await source.search("kagurabachi", page: 1, filters: [])
    #expect(found.items.map(\.id) == ["7529/kagurabachi"])
    #expect(found.items.first?.title == "Kagurabachi")
    #expect(transport.requests.last?.query("q") == ["kagurabachi"])

    let genres = try await source.genres()
    #expect(genres.count == 4)
    #expect(genres.first == GenreOption(id: "Action", name: "Action"))
}

@Test func mangaPillDetailAndChapters() async throws {
    let (source, _) = pill([route("/manga/7529/kagurabachi", "mangapill/detail.html")])
    let detail = try await source.detail(mangaID: "7529/kagurabachi")
    #expect(detail.title == "Kagurabachi")
    #expect(detail.coverURL?.absoluteString == "https://cdn.readdetectiveconan.com/file/mangapill/i/7529.jpeg")
    #expect(detail.status == .ongoing)
    #expect(detail.genres == ["Action", "Drama", "Fantasy", "Shounen", "Supernatural"])
    #expect(detail.description?.hasPrefix("Young Chihiro") == true)
    #expect(detail.description?.contains("\n") == true)

    let chapters = try await source.chapters(mangaID: "7529/kagurabachi")
    #expect(chapters.map(\.number) == [1, 2, 141, 142])
    #expect(chapters[0].id == "chapters/7529-10001000/kagurabachi-chapter-1")
    #expect(chapters[0].title == "Chapter 1")
    #expect(chapters[0].url?.absoluteString == "https://mangapill.com/chapters/7529-10001000/kagurabachi-chapter-1")
    await #expect(throws: SourceError.self) { try await source.detail(mangaID: "../etc") }
}

@Test func mangaPillPages() async throws {
    let (source, transport) = pill([route("/kagurabachi-chapter-1", "mangapill/chapter.html")])
    let urls = try await source.pageURLs(chapterID: "chapters/7529-10001000/kagurabachi-chapter-1")
    #expect(urls.count == 3)
    #expect(urls[0].absoluteString.hasSuffix("/7529/10001000/019bbb88-9275-79a8-8f0e-b9ddacf4959d/1.jpeg"))
    #expect(transport.requests.first?.url?.path == "/chapters/7529-10001000/kagurabachi-chapter-1")
    #expect(source.imageHeaders["Referer"] == "https://mangapill.com/")
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "manga/1/berserk") }
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "chapters/../search") }
}

@Test func mangaPillStatusWords() {
    #expect(MangaPillSource.status("publishing") == .ongoing)
    #expect(MangaPillSource.status("finished") == .completed)
    #expect(MangaPillSource.status("on hiatus") == .hiatus)
    #expect(MangaPillSource.status("discontinued") == .cancelled)
    #expect(MangaPillSource.status(nil) == .unknown)
}
