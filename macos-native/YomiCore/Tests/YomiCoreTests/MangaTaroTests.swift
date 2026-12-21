import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

private func taro(_ routes: [FixtureTransport.Route]) -> (MangaTaroSource, FixtureTransport) {
    let transport = FixtureTransport(routes)
    var source = MangaTaroSource(client: transport.client)
    source.now = { Date(timeIntervalSince1970: 1_797_589_800) } // 2026-12-18 10:30 UTC
    return (source, transport)
}

private func body(_ request: URLRequest?) -> [String: Any] {
    (request?.httpBody).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
}

@Test func mangaTaroPopularUsesCatalogueSort() async throws {
    let (source, transport) = taro([route("/wp-json/manga/v1/load", "mangataro/popular.json")])
    let page = try await source.popular(page: 2)
    #expect(page.items.map(\.id) == ["one-piece", "gachiakuta", "blue-lock"])
    #expect(page.items[0].title == "One Piece")
    #expect(page.items[0].coverURL != nil)
    #expect(page.items[0].url?.absoluteString == "https://mangataro.org/manga/one-piece")
    #expect(page.hasNextPage)
    let request = try #require(transport.requests.first)
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    let sent = body(request)
    #expect(sent["sort"] as? String == "popular_desc")
    #expect(sent["page"] as? Int == 2)
    #expect(sent["genres"] as? String == "[]")
}

@Test func mangaTaroLatestAndSearch() async throws {
    let (source, transport) = taro([
        route("/latest-chapters", "mangataro/latest.json"),
        route("/wp-json/manga/v1/load", "mangataro/search.json"),
    ])
    let latest = try await source.latest(page: 1)
    #expect(latest.items.map(\.id) == ["ishigami-senki", "kamudo", "a-fortune-telling-princess"])
    #expect(latest.items[0].title == "Ishigami Senki")
    #expect(latest.hasNextPage)

    let found = try await source.search("blame", page: 1, filters: [])
    #expect(found.items.contains { $0.id == "blame" && $0.title == "Blame!" })
    #expect(body(transport.requests.last)["search"] as? String == "blame")

    _ = try await source.byGenre("29", page: 1)
    #expect(body(transport.requests.last)["genres"] as? String == "[\"29\"]")
}

@Test func mangaTaroGenresSkipRareTags() async throws {
    let (source, _) = taro([route("/browse", "mangataro/browse.html")])
    let genres = try await source.genres()
    #expect(genres.map(\.name) == ["Action", "Long Strip", "Manga", "Romance"])
    #expect(genres.first?.id == "7")
}

@Test func mangaTaroDetail() async throws {
    let (source, _) = taro([route("/manga/blame", "mangataro/detail.html")])
    let detail = try await source.detail(mangaID: "blame")
    #expect(detail.title == "Blame!")
    #expect(detail.author == "Nihei, Tsutomu")
    #expect(detail.status == .completed)
    #expect(detail.coverURL?.absoluteString == "https://mangataro.org/content/media/174389l.webp")
    #expect(detail.genres.first == "Action")
    #expect(detail.description?.hasPrefix("In an enormous steel labyrinth") == true)
    #expect(detail.url?.absoluteString == "https://mangataro.org/manga/blame")
    await #expect(throws: SourceError.self) { try await source.detail(mangaID: "../wp-admin") }
}

@Test func mangaTaroChaptersSendSignedToken() async throws {
    let (source, transport) = taro([
        route("/manga/blame", "mangataro/detail.html"),
        route("/auth/manga-chapters", "mangataro/chapters.json"),
    ])
    let chapters = try await source.chapters(mangaID: "blame")
    #expect(chapters.map(\.id) == ["156253", "156649", "156658"])
    #expect(chapters.map(\.number) == [1, 64, 65])
    #expect(chapters[0].title == "Chapter 1 - Vol.1 LOG.1: Net Terminal Gene")
    #expect(chapters[2].title == "Chapter 65 - Omission")
    let request = try #require(transport.requests.last)
    #expect(request.query("manga_id") == ["156247"])
    #expect(request.query("_ts") == ["1797589800"])
    #expect(request.query("_t") == ["411b629eaee78e1e"])
    #expect(request.value(forHTTPHeaderField: "Referer") == "https://mangataro.org/manga/blame")
}

@Test func mangaTaroPages() async throws {
    let (source, transport) = taro([route("/auth/chapter-content", "mangataro/pages.json")])
    let urls = try await source.pageURLs(chapterID: "156253")
    #expect(urls.count == 3)
    #expect(urls[0].absoluteString.hasSuffix("/001.webp"))
    #expect(transport.requests.first?.query("chapter_id") == ["156253"])
    #expect(source.imageHeaders["Referer"] == "https://mangataro.org/")
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "ch1-156253") }
}

@Test func mangaTaroAcceptsMigratedTachiyomiIDs() throws {
    // v4 maps old Tachiyomi MangaTaro rows to these id shapes (LegacySourceTests).
    let manga = try #require(LegacySource.manga(sourceID: "tachiyomi:8358097306709528603", mangaID: #"{"id":"156247","slug":"blame"}"#))
    #expect(manga.sourceID == MangaTaroSource().id)
    #expect(manga.mangaID == "blame")
    #expect(LegacySource.chapterID(sourceID: "tachiyomi:8358097306709528603", chapterID: "/read/blame/ch1-156253") == "156253")
}
