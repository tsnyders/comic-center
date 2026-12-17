import Foundation
import GRDB
import Testing
@testable import YomiCore

/// A title with chapters 1...count; returns the title id and the chapter ids in order.
private func stored(_ db: AppDatabase, count: Int) throws -> (Int64, [Int64]) {
    try db.writer.write { db in
        var manga = MangaRecord(sourceID: "fake_en", sourceMangaID: "m", title: "T", inLibrary: true)
        try manga.insert(db)
        var ids: [Int64] = []
        // Inserted newest first, so row order differs from reading order.
        for number in (1...count).reversed() {
            var chapter = ChapterRecord(mangaID: manga.id!, sourceChapterID: "c\(number)", title: "", number: Double(number))
            try chapter.insert(db)
            ids.insert(chapter.id!, at: 0)
        }
        return (manga.id!, ids)
    }
}

private func readState(_ db: AppDatabase, _ mangaID: Int64) throws -> [Bool] {
    try #require(try db.titleDetailPage(mangaID: mangaID)).chapters.map(\.isRead)
}

@Test func markChaptersReadAndUnread() async throws {
    let db = try AppDatabase.inMemory()
    let (manga, ids) = try stored(db, count: 4)
    try await db.writer.write { try $0.execute(sql: "UPDATE chapter SET lastPageRead = 7 WHERE id = ?", arguments: [ids[1]]) }

    try await db.setRead(true, chapterIDs: [ids[1], ids[3]])
    #expect(try readState(db, manga) == [false, true, false, true])
    try await db.setRead(false, chapterIDs: [ids[1]])
    #expect(try readState(db, manga) == [false, false, false, true])
    #expect(try db.titleDetailPage(mangaID: manga)?.chapters[1].lastPageRead == 0)
    try await db.setRead(true, chapterIDs: [])
}

@Test func markPreviousFollowsReadingOrder() async throws {
    let db = try AppDatabase.inMemory()
    let (manga, ids) = try stored(db, count: 5)
    try await db.markPreviousRead(chapterID: ids[3])
    #expect(try readState(db, manga) == [true, true, true, false, false])
    try await db.markPreviousRead(chapterID: ids[0])
    try await db.markPreviousRead(chapterID: 999)
    #expect(try readState(db, manga) == [true, true, true, false, false])
}

@Test func filterSortAndProgress() throws {
    func chapter(_ n: Double, read: Bool = false, removed: Bool = false, page: Int = 0, of count: Int = 0) -> ChapterRecord {
        ChapterRecord(
            mangaID: 1, sourceChapterID: "c\(n)", title: "", number: n,
            isRead: read, lastPageRead: page, pageCount: count, isRemoved: removed)
    }
    let page = TitleDetailPage(
        manga: MangaRecord(sourceID: "fake_en", sourceMangaID: "m", title: "T"),
        chapters: [chapter(1, read: true), chapter(2, page: 4, of: 20), chapter(3, removed: true), chapter(4)])
    #expect(page.chapters(unreadOnly: false, newestFirst: true).map(\.number) == [4, 3, 2, 1])
    #expect(page.chapters(unreadOnly: true, newestFirst: false).map(\.number) == [2, 4])

    #expect(page.chapters[1].progressText == "Page 5 of 20")
    #expect(page.chapters[0].progressText == nil)
    #expect(page.chapters[3].progressText == nil)
    var opened = chapter(5)
    opened.readAt = Date()
    #expect(opened.progressText == "Page 1")
}

/// Marking chapters on the title screen reaches the Library's live page (its unread badges)
/// and the title screen's own observation, without either screen reloading by hand.
@Test func markingChaptersUpdatesTheLibraryLive() async throws {
    let db = try AppDatabase.inMemory()
    let (manga, ids) = try stored(db, count: 3)
    var library = db.libraryPages(LibraryQuery()).makeAsyncIterator()
    var title = db.titleDetailPages(mangaID: manga).makeAsyncIterator()
    #expect(try await library.next()?.items.first?.unreadCount == 3)
    #expect(try await title.next()??.chapters.filter(\.isRead).count == 0)

    try await db.setRead(true, chapterIDs: [ids[0]])
    #expect(try await library.next()?.items.first?.unreadCount == 2)
    #expect(try await title.next()??.chapters.filter(\.isRead).count == 1)

    try await db.markPreviousRead(chapterID: ids[2])
    #expect(try await library.next()?.items.first?.unreadCount == 1)

    try await db.setRead(false, chapterIDs: ids)
    #expect(try await library.next()?.items.first?.unreadCount == 3)
}
