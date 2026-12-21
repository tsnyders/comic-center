import Foundation
import GRDB
import Testing
@testable import YomiCore

private func seededTitle(_ db: AppDatabase) throws -> (MangaRecord, [ChapterRecord]) {
    try db.writer.write { db in
        var manga = MangaRecord(
            sourceID: "mangadex_en_v5", sourceMangaID: "abc", title: "Frieren",
            coverURL: URL(string: "https://uploads.mangadex.org/covers/abc/x.jpg.512.jpg"),
            genres: ["Adventure", "Fantasy"], status: .ongoing, inLibrary: true)
        try manga.insert(db)
        var chapters: [ChapterRecord] = []
        for (n, id) in [(1.0, "c1"), (2.0, "c2"), (2.5, "c2.5")] {
            var chapter = ChapterRecord(
                mangaID: manga.id!, info: ChapterInfo(id: id, title: "Chapter \(n)", number: n))
            try chapter.insert(db)
            chapters.append(chapter)
        }
        return (manga, chapters)
    }
}

@Test func mangaRoundTripsThroughSchema() throws {
    let db = try AppDatabase.inMemory()
    let (manga, _) = try seededTitle(db)
    let loaded = try db.writer.read { try MangaRecord.fetchOne($0, key: manga.id) }
    #expect(loaded == manga)
    #expect(loaded?.sourceKey == "mangadex_en_v5::abc")
}

@Test func chapterIDsAreUniquePerTitle() throws {
    let db = try AppDatabase.inMemory()
    let (manga, _) = try seededTitle(db)
    #expect(throws: DatabaseError.self) {
        try db.writer.write { db in
            var dup = ChapterRecord(mangaID: manga.id!, sourceChapterID: "c1", title: "dup")
            try dup.insert(db)
        }
    }
    #expect(throws: DatabaseError.self) {
        try db.writer.write { db in
            var dup = MangaRecord(sourceID: "mangadex_en_v5", sourceMangaID: "abc", title: "dup")
            try dup.insert(db)
        }
    }
}

@Test func deletingTitleCascadesToChaptersAndCategories() throws {
    let db = try AppDatabase.inMemory()
    let (manga, _) = try seededTitle(db)
    try db.writer.write { db in
        try manga.addToCategories(db, names: ["Reading", "Favourites", "Reading"])
        _ = try manga.delete(db)
    }
    let (chapters, links, categories) = try db.writer.read { db in
        (try ChapterRecord.fetchCount(db), try MangaCategoryRecord.fetchCount(db), try CategoryRecord.fetchCount(db))
    }
    #expect(chapters == 0)
    #expect(links == 0)
    #expect(categories == 2)
}

@Test func categoriesKeepOrderAndMembership() throws {
    let db = try AppDatabase.inMemory()
    let (manga, _) = try seededTitle(db)
    try db.writer.write { db in try manga.addToCategories(db, names: ["Reading", "Favourites"]) }
    #expect(try db.categories().map(\.name) == ["Reading", "Favourites"])
    #expect(try db.categoryNames(mangaID: manga.id!) == ["Reading", "Favourites"])
}

@Test func progressUpdatesResumePointAndHistory() throws {
    let db = try AppDatabase.inMemory()
    let (manga, chapters) = try seededTitle(db)
    let early = Date(timeIntervalSince1970: 1_000)
    let late = Date(timeIntervalSince1970: 2_000)
    try db.saveProgress(chapterID: chapters[0].id!, page: 18, finished: true, at: early)
    try db.saveProgress(chapterID: chapters[2].id!, page: 4, finished: false, at: late)

    let reloaded = try db.writer.read { try MangaRecord.fetchOne($0, key: manga.id)! }
    #expect(reloaded.lastChapterID == "c2.5")
    #expect(reloaded.lastChapterNumber == 2.5)
    #expect(reloaded.lastPage == 4)
    #expect(reloaded.lastReadAt == late)
    #expect(try db.unreadCount(mangaID: manga.id!) == 2)

    let history = try db.history()
    #expect(history.map(\.chapter.sourceChapterID) == ["c2.5", "c1"])
    #expect(history.first?.manga.title == "Frieren")
}
