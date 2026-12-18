import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

private func demonic(_ routes: [FixtureTransport.Route]) -> (DemonicScansSource, FixtureTransport) {
    let transport = FixtureTransport(routes)
    return (DemonicScansSource(client: transport.client), transport)
}

@Test func demonicPopularReadsAdvancedList() async throws {
    let (source, transport) = demonic([route("/advanced.php", "demonicscans/popular.html")])
    let page = try await source.popular(page: 2)
    #expect(page.items.count == 3)
    #expect(page.hasNextPage)
    let first = try #require(page.items.first)
    #expect(first.id == "Martial-Peak")
    #expect(!first.title.isEmpty)
    #expect(first.coverURL != nil)
    #expect(first.url?.absoluteString == "https://demonicscans.org/manga/Martial-Peak")
    let request = try #require(transport.requests.first)
    #expect(request.query("list") == ["2"])
    #expect(request.query("orderby") == ["VIEWS DESC"])
    #expect(request.value(forHTTPHeaderField: "Referer") == "https://demonicscans.org/")
}

@Test func demonicLatestSkipsAds() async throws {
    let (source, transport) = demonic([route("/lastupdates.php", "demonicscans/latest.html")])
    let page = try await source.latest(page: 1)
    #expect(page.items.map(\.id) == [
        "I-Became-the-Owner-of-a-Poor-Estate",
        "Basic-Attacks-Infinitely-Stack-Health,-I-Blow-Up-Kings-With-a-Single-Arrow",
    ])
    #expect(page.hasNextPage)
    #expect(!page.items.contains { $0.id == "Sponsored" })
    #expect(page.items.allSatisfy { !$0.title.isEmpty && $0.title != "Unknown" && $0.coverURL != nil })
    #expect(transport.requests.first?.query("list") == ["1"])
}

@Test func demonicSearchIsOnePage() async throws {
    let (source, transport) = demonic([route("/search.php", "demonicscans/search.html")])
    let page = try await source.search("murim", page: 1, filters: [])
    #expect(page.items.count == 3)
    #expect(!page.hasNextPage)
    #expect(page.items.contains { $0.id == "Murim-Login" && $0.title == "Murim Login" })
    #expect(transport.requests.first?.query("manga") == ["murim"])
    let next = try await source.search("murim", page: 2, filters: [])
    #expect(next.items.isEmpty)
    #expect(transport.requests.count == 1)
}

@Test func demonicDetail() async throws {
    let (source, _) = demonic([route("/manga/Pick-Me-Up", "demonicscans/detail.html")])
    let detail = try await source.detail(mangaID: "Pick-Me-Up")
    #expect(detail.title == "Pick Me Up")
    #expect(detail.status == .ongoing)
    #expect(detail.author == nil)
    #expect(detail.genres.first == "Isekai")
    #expect(Set(detail.genres).count == detail.genres.count)
    #expect(detail.coverURL?.absoluteString == "https://readermc.org/images/thumbnails/Pick%20Me%20Up.jpg")
    #expect(detail.description?.hasPrefix("In the mobile gacha game") == true)
}

@Test func demonicChaptersAscending() async throws {
    let (source, _) = demonic([route("/manga/Pick-Me-Up", "demonicscans/detail.html")])
    let chapters = try await source.chapters(mangaID: "Pick-Me-Up")
    #expect(chapters.count == 5)
    #expect(chapters.map(\.number) == [1, 2, 230, 231, 232])
    let last = try #require(chapters.last)
    #expect(last.id == "chaptered.php?manga=11699&chapter=232")
    #expect(last.title == "Chapter 232")
    #expect(last.uploadDate == Date.iso8601("2026-12-16"))
    #expect(last.url?.absoluteString == "https://demonicscans.org/chaptered.php?manga=11699&chapter=232")
}

@Test func demonicPagesEscapeSpaces() async throws {
    let (source, transport) = demonic([route("/chaptered.php", "demonicscans/chapter.html")])
    let urls = try await source.pageURLs(chapterID: "chaptered.php?manga=11699&chapter=1")
    #expect(urls.map(\.absoluteString) == (1...3).map { "https://mangafirst.org/Pick%20Me%20Up/1/\($0).webp" })
    #expect(transport.requests.first?.query("manga") == ["11699"])
    #expect(transport.requests.first?.query("chapter") == ["1"])
    #expect(source.imageHeaders["Referer"] == "https://demonicscans.org/")

    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "chaptered.php?manga=../x") }
    await #expect(throws: SourceError.self) { try await source.pageURLs(chapterID: "../../etc") }
}

@Test func demonicIDsFromLinks() {
    #expect(DemonicScansSource.slug("/manga/Murim%252DLogin") == "Murim-Login")
    #expect(DemonicScansSource.slug("https://demonicscans.org/manga/Pick-Me-Up?x=1") == "Pick-Me-Up")
    #expect(DemonicScansSource.slug("/search.php") == nil)
    #expect(DemonicScansSource.chapterID("/manga/Pick-Me-Up/chapter-1") == "Pick-Me-Up/chapter-1")
    #expect(DemonicScansSource.chapterID("/chaptered.php?manga=1&chapter=2") == "chaptered.php?manga=1&chapter=2")
}
