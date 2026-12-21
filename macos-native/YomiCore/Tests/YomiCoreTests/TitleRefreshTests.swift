import Foundation
import GRDB
import Testing
@testable import YomiCore

/// A source that answers `detail` and `chapters` from fixed values and fails everything else.
struct FakeSource: MangaSource {
    var id = "fake_en"
    var name = "Fake"
    var baseURL = URL(string: "https://fake.example")!
    var language = "en"
    var imageHeaders: [String: String] { [:] }
    var detail: MangaDetail
    var chapterList: [ChapterInfo]
    var failure: SourceError?

    func popular(page: Int) async throws -> Page<MangaSummary> { throw SourceError.unsupported("popular") }
    func latest(page: Int) async throws -> Page<MangaSummary> { throw SourceError.unsupported("latest") }
    func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        throw SourceError.unsupported("search")
    }
    func detail(mangaID: String) async throws -> MangaDetail {
        if let failure { throw failure }
        return detail
    }
    func chapters(mangaID: String) async throws -> [ChapterInfo] {
        if let failure { throw failure }
        return chapterList
    }
    func pageURLs(chapterID: String) async throws -> [URL] { [] }
}

private func chapter(_ id: String, _ number: Double, uploaded: TimeInterval? = nil) -> ChapterInfo {
    ChapterInfo(id: id, title: "Chapter \(id)", number: number, uploadDate: uploaded.map(Date.init(timeIntervalSince1970:)))
}

/// A stored title of the fake source with chapters "1"…"n"; returns its row id.
private func storedTitle(_ db: AppDatabase, chapters: Int, read: Int = 0) throws -> Int64 {
    try db.writer.write { db in
        var manga = MangaRecord(
            sourceID: "fake_en", sourceMangaID: "m1", title: "Old title", author: "Old author",
            description: "Old description", genres: ["Old"], status: .ongoing, inLibrary: true)
        try manga.insert(db)
        for n in 1...max(chapters, 1) where n <= chapters {
            var record = ChapterRecord(
                mangaID: manga.id!, sourceChapterID: "\(n)", title: "Ch \(n)", number: Double(n),
                uploadDate: Date(timeIntervalSince1970: Double(n)), isRead: n <= read,
                lastPageRead: n == read + 1 ? 4 : 0, pageCount: n == read + 1 ? 20 : 0)
            try record.insert(db)
        }
        return manga.id!
    }
}

private func chapters(_ db: AppDatabase, _ mangaID: Int64) throws -> [String: ChapterRecord] {
    try db.writer.read { db in
        Dictionary(uniqueKeysWithValues: try ChapterRecord.filter(Column("mangaID") == mangaID).fetchAll(db)
            .map { ($0.sourceChapterID, $0) })
    }
}

@Test func refreshUpdatesMetadataAndKeepsChapterState() async throws {
    let db = try AppDatabase.inMemory()
    let id = try storedTitle(db, chapters: 3, read: 1)
    let source = FakeSource(
        detail: MangaDetail(
            id: "m1", title: "New title", coverURL: URL(string: "https://fake.example/c.jpg"),
            author: nil, description: "New description", genres: ["Action", "Drama"], status: .completed),
        chapterList: [chapter("1", 1, uploaded: 999), chapter("2", 2, uploaded: 999), chapter("3", 3), chapter("4", 4, uploaded: 400)])

    let result = try await db.refreshTitle(mangaID: id, sources: SourceRegistry([source]), at: Date(timeIntervalSince1970: 500))
    #expect(result.added == 1 && result.removed == 0 && result.addedChapterIDs.count == 1)

    let manga = try #require(try await db.writer.read { try MangaRecord.fetchOne($0, key: id) })
    #expect(manga.title == "New title")
    #expect(manga.author == "Old author") // the source sent none
    #expect(manga.description == "New description")
    #expect(manga.genres == ["Action", "Drama"])
    #expect(manga.status == .completed)
    #expect(manga.coverURL == URL(string: "https://fake.example/c.jpg"))
    #expect(manga.updatedAt == Date(timeIntervalSince1970: 500))
    #expect(manga.inLibrary)

    let rows = try chapters(db, id)
    #expect(rows.count == 4)
    #expect(rows["1"]?.isRead == true)
    #expect(rows["1"]?.title == "Chapter 1")
    #expect(rows["1"]?.uploadDate == Date(timeIntervalSince1970: 1)) // kept
    #expect(rows["2"]?.lastPageRead == 4)
    #expect(rows["2"]?.pageCount == 20)
    #expect(rows["4"]?.isRead == false)
    #expect(rows["4"]?.uploadDate == Date(timeIntervalSince1970: 400))
    #expect(rows["4"]?.dateFetched == Date(timeIntervalSince1970: 500))
}

@Test func refreshFlagsRemovedChaptersAndRestoresThem() async throws {
    let db = try AppDatabase.inMemory()
    let id = try storedTitle(db, chapters: 3, read: 3)
    let detail = MangaDetail(id: "m1", title: "T")
    let registry = { (list: [ChapterInfo]) in SourceRegistry([FakeSource(detail: detail, chapterList: list)]) }

    // Chapter 2 is gone and nothing new takes its number: flagged, still read, out of the counts.
    var result = try await db.refreshTitle(mangaID: id, sources: registry([chapter("1", 1), chapter("3", 3)]))
    #expect(result == TitleRefreshResult(added: 0, removed: 1))
    var rows = try chapters(db, id)
    #expect(rows["2"]?.isRemoved == true)
    #expect(rows["2"]?.isRead == true)
    #expect(try db.libraryPage(LibraryQuery()).items.first?.chapterCount == 2)

    // It comes back: the flag clears and its read state is intact.
    result = try await db.refreshTitle(mangaID: id, sources: registry([chapter("1", 1), chapter("2", 2), chapter("3", 3)]))
    #expect(result == TitleRefreshResult(added: 0, removed: 0))
    rows = try chapters(db, id)
    #expect(rows["2"]?.isRemoved == false)
    #expect(rows["2"]?.isRead == true)

    // An empty list is treated as a source hiccup: nothing is removed.
    result = try await db.refreshTitle(mangaID: id, sources: registry([]))
    #expect(result == TitleRefreshResult(added: 0, removed: 0))
    #expect(try chapters(db, id).values.allSatisfy { !$0.isRemoved })
}

@Test func refreshMovesReadStateToARekeyedChapter() async throws {
    let db = try AppDatabase.inMemory()
    let id = try storedTitle(db, chapters: 2, read: 2)
    try await db.writer.write { try $0.execute(sql: "UPDATE manga SET lastChapterID = '2' WHERE id = ?", arguments: [id]) }
    // The source now calls chapter 2 "m1::uuid::2" (the Asura id an Android backup rounded).
    let source = FakeSource(detail: MangaDetail(id: "m1", title: "T"), chapterList: [chapter("1", 1), chapter("m1::uuid::2", 2)])

    let result = try await db.refreshTitle(mangaID: id, sources: SourceRegistry([source]))
    #expect(result == TitleRefreshResult(added: 0, removed: 0))
    let rows = try chapters(db, id)
    #expect(rows.keys.sorted() == ["1", "m1::uuid::2"])
    #expect(rows["m1::uuid::2"]?.isRead == true)
    let manga = try #require(try await db.writer.read { try MangaRecord.fetchOne($0, key: id) })
    #expect(manga.lastChapterID == "m1::uuid::2")
}

@Test func refreshIgnoresRepeatedChapterIDs() async throws {
    let db = try AppDatabase.inMemory()
    let id = try storedTitle(db, chapters: 0)
    let source = FakeSource(detail: MangaDetail(id: "m1", title: "T"), chapterList: [chapter("a", 1), chapter("a", 1), chapter("b", 2)])
    let result = try await db.refreshTitle(mangaID: id, sources: SourceRegistry([source]))
    #expect(result.added == 2 && result.removed == 0 && result.addedChapterIDs.count == 2)
}

@Test func refreshFailsWithoutTheSourceAndLeavesTheTitleAlone() async throws {
    let db = try AppDatabase.inMemory()
    let id = try storedTitle(db, chapters: 2)
    await #expect(throws: TitleRefreshError.sourceUnavailable("fake_en")) {
        try await db.refreshTitle(mangaID: id, sources: SourceRegistry([]))
    }
    let failing = FakeSource(detail: MangaDetail(id: "m1", title: "T"), chapterList: [], failure: .invalidResponse("down"))
    await #expect(throws: SourceError.invalidResponse("down")) {
        try await db.refreshTitle(mangaID: id, sources: SourceRegistry([failing]))
    }
    #expect(try chapters(db, id).count == 2)
    await #expect(throws: TitleRefreshError.titleNotFound) {
        try await db.refreshTitle(mangaID: 999, sources: SourceRegistry([failing]))
    }
}

@Test func htmlDescriptionsBecomeParagraphs() {
    let html = """
        <p>When disaster strikes,<br>hope is <b>humanity&#39;s</b> first&nbsp;order.</p>
        <p>  Read   it &amp; weep &mdash; &#x263A;  </p><ul><li>One</li><li>Two</li></ul><div></div>
        """
    #expect(HTMLText.plainText(html) == """
        When disaster strikes,
        hope is humanity's first order.

        Read it & weep — ☺

        • One
        • Two
        """)
    // Plain text keeps its own line breaks; unknown entities and lone ampersands stay.
    #expect(HTMLText.plainText("Line one\r\n\r\n\r\nLine two & more &bogus;") == "Line one\n\nLine two & more &bogus;")
    #expect(HTMLText.plainText("a < b and c > d") == "a < b and c > d")
}
