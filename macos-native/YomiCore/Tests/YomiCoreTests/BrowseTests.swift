import Foundation
import GRDB
import Testing
@testable import YomiCore

private func summaries(_ ids: String...) -> [MangaSummary] {
    ids.map { MangaSummary(id: $0, title: "Title \($0)") }
}

// MARK: BrowseFeed

@Test func feedLoadsPagesInOrderWithoutRepeats() throws {
    var feed = BrowseFeed(sourceID: "s", listing: .popular)
    let firstAsked = feed.next()
    let first = try #require(firstAsked)
    #expect(first.page == 1)
    #expect(feed.phase == .loading)
    #expect(feed.next() == nil, "one request at a time")
    feed.receive(Page(items: summaries("a", "b", "a"), hasNextPage: true), for: first)
    #expect(feed.items.map(\.id) == ["a", "b"])
    #expect(feed.phase == .idle)

    let secondAsked = feed.next()
    let second = try #require(secondAsked)
    #expect(second.page == 2)
    feed.receive(Page(items: summaries("b", "c"), hasNextPage: false), for: second)
    #expect(feed.items.map(\.id) == ["a", "b", "c"])
    #expect(feed.phase == .finished)
    #expect(feed.next() == nil)
}

@Test func feedEndsWhenAPageAddsNothingNew() throws {
    var feed = BrowseFeed(sourceID: "s", listing: .latest)
    let firstAsked = feed.next()
    let first = try #require(firstAsked)
    feed.receive(Page(items: summaries("a", "b"), hasNextPage: true), for: first)
    let secondAsked = feed.next()
    let second = try #require(secondAsked)
    // A source that repeats its last page and still says there is more.
    feed.receive(Page(items: summaries("a", "b"), hasNextPage: true), for: second)
    #expect(feed.phase == .finished)
    #expect(feed.items.count == 2)
}

@Test func emptyFirstPageFinishesTheFeed() throws {
    var feed = BrowseFeed(sourceID: "s", listing: .search("nothing"))
    let firstAsked = feed.next()
    let first = try #require(firstAsked)
    feed.receive(Page(items: [], hasNextPage: true), for: first)
    #expect(feed.items.isEmpty)
    #expect(feed.phase == .finished)
}

@Test func failureKeepsItemsAndRetriesTheSamePage() throws {
    var feed = BrowseFeed(sourceID: "s", listing: .popular)
    let firstAsked = feed.next()
    let first = try #require(firstAsked)
    feed.receive(Page(items: summaries("a"), hasNextPage: true), for: first)
    let secondAsked = feed.next()
    let second = try #require(secondAsked)
    feed.fail(SourceError.invalidResponse("Bad JSON"), for: second)
    #expect(feed.phase == .failed("Bad JSON"))
    #expect(feed.items.map(\.id) == ["a"])
    #expect(feed.next() == nil, "a failure waits for Retry")

    let againAsked = feed.retry()
    let again = try #require(againAsked)
    #expect(again.page == 2)
    feed.receive(Page(items: summaries("b"), hasNextPage: true), for: again)
    #expect(feed.items.map(\.id) == ["a", "b"])
    #expect(feed.phase == .idle)
}

@Test func staleAnswersAreDropped() throws {
    var feed = BrowseFeed(sourceID: "s", listing: .popular)
    let firstAsked = feed.next()
    let first = try #require(firstAsked)
    let other = BrowseRequest(sourceID: "s", listing: .latest, page: 1)
    feed.receive(Page(items: summaries("x"), hasNextPage: true), for: other)
    feed.fail(SourceError.invalidResponse("late"), for: other)
    #expect(feed.items.isEmpty)
    #expect(feed.phase == .loading)
    feed.receive(Page(items: summaries("a"), hasNextPage: true), for: first)
    // The same answer again (a duplicate callback) is not the request in flight any more.
    feed.receive(Page(items: summaries("b"), hasNextPage: true), for: first)
    #expect(feed.items.map(\.id) == ["a"])
}

@Test func cancelledRequestCanBeAskedAgain() throws {
    var feed = BrowseFeed(sourceID: "s", listing: .popular)
    let firstAsked = feed.next()
    let first = try #require(firstAsked)
    feed.cancel(first)
    #expect(feed.phase == .idle)
    let again = feed.next()
    #expect(again?.page == 1)
    #expect(BrowseFeed.isCancellation(CancellationError()))
    #expect(BrowseFeed.isCancellation(URLError(.cancelled)))
    #expect(!BrowseFeed.isCancellation(URLError(.timedOut)))
}

/// Answers each listing with its name so the routing can be checked.
private struct ListingSource: MangaSource {
    let id = "listing"
    let name = "Listing"
    let baseURL = URL(string: "https://listing.example")!
    let language = "en"
    var imageHeaders: [String: String] { [:] }
    private func named(_ name: String, _ page: Int) -> Page<MangaSummary> {
        Page(items: [MangaSummary(id: "\(name)-\(page)", title: name)], hasNextPage: true)
    }
    func popular(page: Int) async throws -> Page<MangaSummary> { named("popular", page) }
    func latest(page: Int) async throws -> Page<MangaSummary> { named("latest", page) }
    func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        named("search:\(query)", page)
    }
    func byGenre(_ genre: GenreOption, page: Int) async throws -> Page<MangaSummary> { named("genre:\(genre.id)", page) }
    func detail(mangaID: String) async throws -> MangaDetail { MangaDetail(id: mangaID, title: mangaID) }
    func chapters(mangaID: String) async throws -> [ChapterInfo] { [] }
    func pageURLs(chapterID: String) async throws -> [URL] { [] }
}

@Test func listingsRouteToTheSourceCalls() async throws {
    let source = ListingSource()
    #expect(try await source.page(of: .popular, page: 2).items.first?.id == "popular-2")
    #expect(try await source.page(of: .latest, page: 1).items.first?.id == "latest-1")
    #expect(try await source.page(of: .search("frieren"), page: 3).items.first?.id == "search:frieren-3")
    let genre = GenreOption(id: "g1", name: "Action")
    #expect(try await source.page(of: .genre(genre), page: 1).items.first?.id == "genre:g1-1")
}

// MARK: Browsed titles

@Test func browsedTitleIsSavedOutsideTheLibraryOnce() async throws {
    let db = try AppDatabase.inMemory()
    let summary = MangaSummary(
        id: "m1", title: "Frieren", coverURL: URL(string: "https://img.example/c.jpg"),
        url: URL(string: "https://site.example/m1"))
    let id = try await db.browsedTitleID(sourceID: "src", summary: summary)
    let again = try await db.browsedTitleID(sourceID: "src", summary: summary)
    #expect(id == again)

    let record = try #require(try await db.writer.read { try MangaRecord.fetchOne($0, key: id) })
    #expect(record.sourceKey == "src::m1")
    #expect(record.title == "Frieren")
    #expect(record.coverURL == summary.coverURL)
    #expect(!record.inLibrary)
    #expect(try db.libraryCount() == 0)
    #expect(try await db.writer.read { try MangaRecord.fetchCount($0) } == 1)

    // The same id on another source is another title.
    let other = try await db.browsedTitleID(sourceID: "other", summary: summary)
    #expect(other != id)
}

@Test func browsedTitleReusesTheLibraryRow() async throws {
    let db = try AppDatabase.inMemory()
    let stored = try await db.writer.write { db in
        var record = MangaRecord(
            sourceID: "src", sourceMangaID: "m1", title: "Library Title", inLibrary: true, lastPage: 7)
        try record.insert(db)
        return record
    }
    let summary = MangaSummary(id: "m1", title: "Source Title", coverURL: URL(string: "https://img.example/c.jpg"))

    let id = try await db.browsedTitleID(sourceID: "src", summary: summary)
    #expect(id == stored.id)
    let record = try #require(try await db.writer.read { try MangaRecord.fetchOne($0, key: id) })
    #expect(record.inLibrary)
    #expect(record.title == "Library Title", "the library's data is kept")
    #expect(record.lastPage == 7)
    #expect(record.coverURL == summary.coverURL, "a missing cover is filled in")
    #expect(try await db.writer.read { try MangaRecord.fetchCount($0) } == 1)
}

@Test func libraryMarksFollowTheLibrary() async throws {
    let db = try AppDatabase.inMemory()
    let id = try await db.browsedTitleID(sourceID: "src", summary: MangaSummary(id: "m1", title: "A"))
    try await db.writer.write { db in
        var other = MangaRecord(sourceID: "other", sourceMangaID: "m2", title: "B", inLibrary: true)
        try other.insert(db)
    }

    var marks = db.libraryMangaIDs(sourceID: "src").makeAsyncIterator()
    #expect(try await marks.next() == [])
    try await db.addToLibrary(mangaID: id)
    #expect(try await marks.next() == ["m1"])
    try await db.removeFromLibrary(mangaID: id)
    #expect(try await marks.next() == [])
}
