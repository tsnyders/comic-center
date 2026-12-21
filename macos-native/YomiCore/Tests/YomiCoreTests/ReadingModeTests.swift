import Foundation
import GRDB
import Testing
@testable import YomiCore

@Test func migrationV2UpgradesAV1Database() throws {
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v1")
    try queue.write { db in
        try db.execute(sql: """
            INSERT INTO manga (id, sourceKey, sourceID, sourceMangaID, title) VALUES (1, 'a::m', 'asurascans_en', 'm', 'A');
            INSERT INTO chapter (mangaID, sourceChapterID, title, isRead) VALUES (1, 'c1', 'One', 1);
            """)
    }
    _ = try AppDatabase(queue) // runs v2
    #expect(try queue.read { try $0.columns(in: "manga").contains { $0.name == "readingMode" } })
    let manga = try #require(try queue.read { try MangaRecord.fetchOne($0, key: 1) })
    #expect(manga.readingMode == nil)
    #expect(manga.effectiveReadingMode == .vertical)
    let chapter = try #require(try queue.read { try ChapterRecord.fetchOne($0) })
    #expect(chapter.isRead && !chapter.isRemoved)
}

@Test func readingModeIsStoredPerTitle() async throws {
    let db = try AppDatabase.inMemory()
    let id = try await db.writer.write { db in
        var manga = MangaRecord(sourceID: "mangadex_en_v5", sourceMangaID: "m", title: "T")
        try manga.insert(db)
        return manga.id!
    }
    #expect(try db.titleDetailPage(mangaID: id)?.manga.effectiveReadingMode == .rightToLeft)
    try await db.setReadingMode(.leftToRight, mangaID: id)
    let stored = try #require(try db.titleDetailPage(mangaID: id)?.manga)
    #expect(stored.readingMode == .leftToRight && stored.effectiveReadingMode == .leftToRight)
    try await db.setReadingMode(nil, mangaID: id)
    #expect(try db.titleDetailPage(mangaID: id)?.manga.readingMode == nil)
}
