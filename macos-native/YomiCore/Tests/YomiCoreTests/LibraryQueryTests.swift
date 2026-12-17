import Foundation
import GRDB
import Testing
@testable import YomiCore

/// Inserts a library title with `chapters` chapters, the first `read` of them read.
@discardableResult
private func addTitle(
    _ db: AppDatabase, _ title: String, chapters: Int = 0, read: Int = 0, inLibrary: Bool = true,
    added: TimeInterval? = nil, lastRead: TimeInterval? = nil, categories: [String] = []
) throws -> Int64 {
    try db.writer.write { db in
        var manga = MangaRecord(
            sourceID: "mangadex_en_v5", sourceMangaID: title, title: title, inLibrary: inLibrary,
            dateAdded: added.map(Date.init(timeIntervalSince1970:)),
            lastChapterNumber: lastRead == nil ? nil : Double(read),
            lastReadAt: lastRead.map(Date.init(timeIntervalSince1970:)))
        try manga.insert(db)
        for n in 0..<chapters {
            var chapter = ChapterRecord(mangaID: manga.id!, sourceChapterID: "\(n)", title: "Ch \(n)", isRead: n < read)
            try chapter.insert(db)
        }
        try manga.addToCategories(db, names: categories)
        return manga.id!
    }
}

@Test func libraryItemsCarryCountsAndResumePoint() throws {
    let db = try AppDatabase.inMemory()
    try addTitle(db, "Frieren", chapters: 5, read: 2, lastRead: 100)
    try addTitle(db, "Cached only", chapters: 3, inLibrary: false)
    let items = try db.libraryPage(LibraryQuery()).items
    #expect(items.map(\.title) == ["Frieren"])
    #expect(items[0].chapterCount == 5)
    #expect(items[0].unreadCount == 3)
    #expect(items[0].readCount == 2)
    #expect(items[0].lastChapterNumber == 2)
    #expect(items[0].lastReadAt == Date(timeIntervalSince1970: 100))
}

@Test func librarySortsEachWay() throws {
    let db = try AppDatabase.inMemory()
    try addTitle(db, "beta", chapters: 4, read: 0, added: 300, lastRead: 10)
    try addTitle(db, "Alpha", chapters: 1, read: 0, added: 100)
    try addTitle(db, "gamma", chapters: 2, read: 0, added: 200, lastRead: 50)
    func titles(_ sort: LibrarySort) throws -> [String] {
        try db.libraryPage(LibraryQuery(sort: sort)).items.map(\.title)
    }
    #expect(try titles(.title) == ["Alpha", "beta", "gamma"])
    #expect(try titles(.lastRead) == ["gamma", "beta", "Alpha"])
    #expect(try titles(.dateAdded) == ["beta", "gamma", "Alpha"])
    #expect(try titles(.unreadCount) == ["beta", "gamma", "Alpha"])
}

@Test func libraryFiltersByCategoryUnreadAndSearch() throws {
    let db = try AppDatabase.inMemory()
    try addTitle(db, "Solo Leveling", chapters: 3, read: 3, categories: ["Manhwa"])
    try addTitle(db, "Tower of God", chapters: 3, read: 1, categories: ["Manhwa", "Favourites"])
    try addTitle(db, "100% Pure", chapters: 1, read: 0)
    let categories = try db.categories()
    let manhwa = categories.first { $0.name == "Manhwa" }!.id
    let favourites = categories.first { $0.name == "Favourites" }!.id

    func titles(_ query: LibraryQuery) throws -> [String] { try db.libraryPage(query).items.map(\.title) }
    #expect(try titles(LibraryQuery(categoryID: manhwa)) == ["Solo Leveling", "Tower of God"])
    #expect(try titles(LibraryQuery(categoryID: favourites)) == ["Tower of God"])
    #expect(try titles(LibraryQuery(unreadOnly: true)) == ["100% Pure", "Tower of God"])
    #expect(try titles(LibraryQuery(search: "  tower ")) == ["Tower of God"])
    #expect(try titles(LibraryQuery(search: "0%")) == ["100% Pure"])
    #expect(try titles(LibraryQuery(search: "_")).isEmpty)
    #expect(try db.libraryPage(LibraryQuery()).categories.map(\.name) == ["Manhwa", "Favourites"])
}

@Test func continueReadingListsRecentTitlesWithUnreadChapters() throws {
    let db = try AppDatabase.inMemory()
    try addTitle(db, "Finished", chapters: 2, read: 2, lastRead: 500)
    try addTitle(db, "Older", chapters: 4, read: 1, lastRead: 100)
    try addTitle(db, "Newer", chapters: 4, read: 2, lastRead: 300)
    try addTitle(db, "Never read", chapters: 4)
    try addTitle(db, "Removed", chapters: 4, read: 1, inLibrary: false, lastRead: 900)
    // The query's filters do not apply to the continue strip.
    let page = try db.libraryPage(LibraryQuery(search: "zzz"))
    #expect(page.items.isEmpty)
    #expect(page.continueReading.map(\.title) == ["Newer", "Older"])
}

@Test func markAllReadAndRemoveFromLibrary() async throws {
    let db = try AppDatabase.inMemory()
    let id = try addTitle(db, "Frieren", chapters: 3, read: 1, categories: ["Reading"])
    try await db.markAllRead(mangaID: id)
    #expect(try db.unreadCount(mangaID: id) == 0)

    try await db.removeFromLibrary(mangaID: id)
    #expect(try db.libraryPage(LibraryQuery()).items.isEmpty)
    let (manga, links, chapters) = try await db.writer.read { db in
        (try MangaRecord.fetchOne(db, key: id), try MangaCategoryRecord.fetchCount(db), try ChapterRecord.fetchCount(db))
    }
    #expect(manga?.inLibrary == false)
    #expect(links == 0)
    #expect(chapters == 3)
}

@Test func libraryPagesUpdateAfterAnImport() async throws {
    let db = try AppDatabase.inMemory()
    var pages = db.libraryPages(LibraryQuery()).makeAsyncIterator()
    #expect(try await pages.next()?.items.isEmpty == true)

    try addTitle(db, "Frieren", chapters: 2)
    #expect(try await pages.next()?.items.map(\.title) == ["Frieren"])
}

@Test func largeLibraryQueryStaysFast() throws {
    let db = try AppDatabase.inMemory()
    try db.writer.write { db in
        for i in 0..<1_000 {
            var manga = MangaRecord(
                sourceID: "mangadex_en_v5", sourceMangaID: "\(i)", title: "Title \(i)", inLibrary: true,
                lastReadAt: i % 3 == 0 ? Date(timeIntervalSince1970: Double(i)) : nil)
            try manga.insert(db)
            for n in 0..<100 {
                var chapter = ChapterRecord(mangaID: manga.id!, sourceChapterID: "\(n)", title: "", isRead: n < 50)
                try chapter.insert(db)
            }
        }
    }
    let clock = ContinuousClock()
    var page = LibraryPage()
    let elapsed = try clock.measure { page = try db.libraryPage(LibraryQuery(sort: .unreadCount)) }
    #expect(page.items.count == 1_000)
    #expect(page.continueReading.count == AppDatabase.continueReadingLimit)
    // 1,000 titles and 100,000 chapters; generous bound for slow CI machines.
    #expect(elapsed < .seconds(2), "library query took \(elapsed)")
    print("libraryPage over 1,000 titles / 100,000 chapters: \(elapsed)")
}
