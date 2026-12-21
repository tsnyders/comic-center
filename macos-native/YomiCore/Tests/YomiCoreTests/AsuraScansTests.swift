import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

private func asura(_ routes: [FixtureTransport.Route]) -> (AsuraScansSource, FixtureTransport) {
    let transport = FixtureTransport(routes)
    return (AsuraScansSource(client: transport.client), transport)
}

@Test func asuraListings() async throws {
    let (source, transport) = asura([route("/series", "asura/popular.json")])
    let page = try await source.popular(page: 2)
    #expect(page.items.count == 3)
    #expect(page.hasNextPage)
    #expect(page.items[0] == MangaSummary(
        id: "top-tier-providence", title: "Top Tier Providence",
        coverURL: page.items[0].coverURL, url: page.items[0].url))
    #expect(page.items[0].coverURL != nil)
    #expect(page.items[0].url?.absoluteString.hasPrefix("https://asurascans.com/comics/") == true)
    let request = try #require(transport.requests.first)
    #expect(request.query("order") == ["rating"])
    #expect(request.query("page") == ["2"])
    #expect(request.value(forHTTPHeaderField: "Referer") == "https://asurascans.com/")

    _ = try await source.search("first order", page: 1, filters: [])
    #expect(transport.requests.last?.query("search") == ["first order"])
}

@Test func asuraDetailReadsSeriesEnvelope() async throws {
    let (source, _) = asura([route("/series/the-first-order", "asura/detail.json")])
    let detail = try await source.detail(mangaID: "the-first-order")
    #expect(detail.title == "The First Order")
    #expect(detail.status == .cancelled)
    #expect(detail.author == "Elbow X Leftist")
    #expect(detail.artist == "AC.QQ")
    #expect(detail.genres.contains("Action"))
    #expect(detail.url?.absoluteString == "https://asurascans.com/comics/the-first-order-a2cee785")
}

@Test func asuraChapterIDsKeepTheExactNumber() async throws {
    let (source, _) = asura([route("/series/the-first-order/chapters", "asura/chapters.json")])
    let chapters = try await source.chapters(mangaID: "the-first-order")
    #expect(chapters.map(\.number) == [1, 10, 10.5, 11, 29])
    let half = chapters[2]
    #expect(half.id == "the-first-order::00000000-0000-4000-8000-000000000105::10.5")
    #expect(half.title == "Chapter 10.5")
    #expect(half.url?.absoluteString == "https://asurascans.com/comics/the-first-order/chapter/10.5")
    // published_at is preferred; created_at is the fallback.
    #expect(half.uploadDate == Date.iso8601("2021-06-01T00:00:00Z"))
    #expect(chapters[3].id.hasSuffix("::11"))
    #expect(Set(chapters.map(\.id)).count == chapters.count)
    #expect(chapters[4].uploadDate == Date.iso8601("2021-12-13T01:08:28Z"))
}

@Test func asuraPagesTryEachStrategy() async throws {
    let uuid = "0af2482f-8f5b-4fea-8222-e0266ba9d7f8"
    let (source, transport) = asura([
        route("/series/the-first-order/chapters/\(uuid)", "asura/pages.json", status: 404),
        route("/series/the-first-order/chapters", query: "number=10.5", "asura/pages.json"),
    ])
    let pages = try await source.pageURLs(chapterID: "the-first-order::\(uuid)::10.5")
    #expect(pages.count == 3)
    #expect(pages[0].absoluteString.hasPrefix("https://cdn.asurascans.com/asura-images/chapters/the-first-order/29/001.webp"))
    #expect(transport.requests.count == 2)
}

@Test func asuraRejectsPathTricks() async {
    let (source, transport) = asura([])
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "../admin::x::1") }
    await #expect(throws: SourceError.self) { try await source.detail(mangaID: "a/b") }
    #expect(transport.requests.isEmpty)
}

@Test func asuraHumanizesSlugs() {
    #expect(AsuraScansSource.humanize(slug: "the-first-order-a2cee785") == "The First Order")
    #expect(AsuraScansSource.format(10) == "10")
    #expect(AsuraScansSource.format(10.5) == "10.5")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["YOMI_LIVE_TESTS"] == "1"))
func asuraLive() async throws {
    let source = AsuraScansSource()
    let first = try #require(try await source.popular(page: 1).items.first)
    let chapters = try await source.chapters(mangaID: first.id)
    let chapter = try #require(chapters.first)
    #expect(try await !source.pageURLs(chapterID: chapter.id).isEmpty)
}
