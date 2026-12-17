import Foundation
import GRDB
import Testing
@testable import YomiCore

/// A title with chapters numbered by `numbers`, inserted in that order; returns its row id.
private func title(_ db: AppDatabase, numbers: [Double?], key: String = "m", inLibrary: Bool = false) throws -> Int64 {
    try db.writer.write { db in
        var manga = MangaRecord(sourceID: "fake_en", sourceMangaID: key, title: "T", inLibrary: inLibrary)
        try manga.insert(db)
        for (i, number) in numbers.enumerated() {
            var chapter = ChapterRecord(mangaID: manga.id!, sourceChapterID: "c\(i)", title: "C\(i)", number: number)
            try chapter.insert(db)
        }
        return manga.id!
    }
}

private func page(_ db: AppDatabase, _ id: Int64) throws -> TitleDetailPage {
    try #require(try db.titleDetailPage(mangaID: id))
}

private func update(_ db: AppDatabase, _ sql: String) throws {
    try db.writer.write { try $0.execute(sql: sql) }
}

@Test func detailPageListsChaptersInReadingOrder() throws {
    let db = try AppDatabase.inMemory()
    let id = try title(db, numbers: [3, nil, 1, 2.5])
    #expect(try page(db, id).chapters.map(\.number) == [1, 2.5, 3, nil])
    #expect(try db.titleDetailPage(mangaID: 999) == nil)
}

@Test func resumeStartsThenContinuesThenMovesOn() throws {
    let db = try AppDatabase.inMemory()
    #expect(try page(db, try title(db, numbers: [], key: "empty")).resume == nil)

    let id = try title(db, numbers: [1, 2, 3])
    var resume = try #require(try page(db, id).resume)
    #expect(resume.isStart && resume.chapter.number == 1)

    // Page 5 of chapter 2 was the last thing read: continue there.
    try update(db, "UPDATE chapter SET isRead = 1 WHERE number = 1")
    try update(db, "UPDATE chapter SET lastPageRead = 4 WHERE number = 2")
    try update(db, "UPDATE manga SET lastChapterID = 'c1'")
    resume = try #require(try page(db, id).resume)
    #expect(!resume.isStart && resume.chapter.number == 2)

    // Chapter 2 finished: the next unread one.
    try update(db, "UPDATE chapter SET isRead = 1 WHERE number = 2")
    #expect(try page(db, id).resume?.chapter.number == 3)

    // Everything read: the last chapter read again.
    try update(db, "UPDATE chapter SET isRead = 1")
    #expect(try page(db, id).resume?.chapter.number == 2)

    // Without a resume point the highest chapter touched anchors it; removed chapters are skipped.
    try update(db, "UPDATE manga SET lastChapterID = NULL")
    try update(db, "UPDATE chapter SET isRead = 0 WHERE number = 3")
    try update(db, "UPDATE chapter SET isRemoved = 1 WHERE number = 3")
    #expect(try page(db, id).resume?.chapter.number == 2)
    #expect(try page(db, id).chapterCount == 2)
}

@Test func libraryAndCategoriesFromTheTitleScreen() async throws {
    let db = try AppDatabase.inMemory()
    let id = try title(db, numbers: [1])
    try await db.addToLibrary(mangaID: id, at: Date(timeIntervalSince1970: 10))
    try await db.addToLibrary(mangaID: id, at: Date(timeIntervalSince1970: 20))
    var detail = try page(db, id)
    #expect(detail.manga.inLibrary)
    #expect(detail.manga.dateAdded == Date(timeIntervalSince1970: 10))

    try await db.addToNewCategory(named: "  Manhwa ", mangaID: id)
    try await db.addToNewCategory(named: " ", mangaID: id)
    detail = try page(db, id)
    #expect(detail.categories.map(\.name) == ["Manhwa"])
    let manhwa = try #require(detail.categories.first?.id)
    #expect(detail.categoryIDs == [manhwa])

    try await db.setCategory(manhwa, contains: false, mangaID: id)
    #expect(try page(db, id).categoryIDs.isEmpty)
    try await db.setCategory(manhwa, contains: true, mangaID: id)
    try await db.setCategory(manhwa, contains: true, mangaID: id)
    #expect(try db.categoryNames(mangaID: id) == ["Manhwa"])
}

@Test func detailPagesFollowRefreshes() async throws {
    let db = try AppDatabase.inMemory()
    let id = try title(db, numbers: [1])
    var pages = db.titleDetailPages(mangaID: id).makeAsyncIterator()
    #expect(try await pages.next()??.chapters.count == 1)
    let source = FakeSource(id: "fake_en", detail: MangaDetail(id: "m", title: "T"), chapterList: [
        ChapterInfo(id: "c0", title: "C0", number: 1), ChapterInfo(id: "new", title: "New", number: 2),
    ])
    try await db.refreshTitle(mangaID: id, sources: SourceRegistry([source]))
    #expect(try await pages.next()??.chapters.map(\.sourceChapterID) == ["c0", "new"])
}

@Test func chapterNumbersReadNaturally() {
    func text(_ number: Double?) -> String? {
        ChapterRecord(mangaID: 1, sourceChapterID: "c", title: "", number: number).numberText
    }
    #expect(text(142) == "142")
    #expect(text(12.5) == "12.5")
    #expect(text(0) == "0")
    #expect(text(nil) == nil)
}
