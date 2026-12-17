import Foundation
import GRDB
import Testing
@testable import YomiCore

// Fixtures were written by the Android app's own BackupService.export (Dart),
// passphrase "correct horse" for the encrypted one.

private func local(_ text: String) -> Date? { Date.iso8601(text, defaultZone: .current) }

private func chapters(_ db: AppDatabase, _ sourceKey: String) throws -> [ChapterRecord] {
    try db.writer.read { db in
        let manga = try #require(try MangaRecord.filter(Column("sourceKey") == sourceKey).fetchOne(db))
        return try ChapterRecord.filter(Column("mangaID") == manga.id).order(Column("number")).fetchAll(db)
    }
}

private func manga(_ db: AppDatabase, _ sourceKey: String) throws -> MangaRecord {
    try #require(try db.writer.read { try MangaRecord.filter(Column("sourceKey") == sourceKey).fetchOne($0) })
}

@Test func plainBackupImportsLibraryProgressAndHistory() throws {
    let db = try AppDatabase.inMemory()
    let result = try db.importBackup(Fixture.data("backup/backup_plain.json"))
    #expect(result == BackupImportResult(
        mangaCount: 2, chapterCount: 4, readChapterCount: 1, categories: ["Reading", "Favorites", "Empty"]))

    let frieren = try manga(db, "mangadex_en_v5::a1b2")
    #expect(frieren.inLibrary)
    #expect(frieren.sourceID == "mangadex_en_v5" && frieren.sourceMangaID == "a1b2")
    #expect(frieren.genres == ["Adventure", "Fantasy"])
    #expect(frieren.status == .ongoing)
    #expect(frieren.url?.absoluteString == "https://mangadex.org/title/a1b2")
    #expect(frieren.lastChapterID == "ch-2" && frieren.lastChapterNumber == 2 && frieren.lastPage == 5)
    #expect(frieren.lastReadAt == local("2025-06-02T21:15:30"))
    #expect(frieren.dateAdded == local("2025-03-01T09:30:00"))

    let rows = try chapters(db, "mangadex_en_v5::a1b2")
    #expect(rows.map(\.sourceChapterID) == ["ch-1", "ch-2", "ch-2.5"])
    #expect(rows.map(\.isRead) == [true, false, false])
    #expect(rows[0].uploadDate == Date.iso8601("2024-01-05T00:00:00Z"))
    #expect(rows[1].lastPageRead == 5 && rows[1].pageCount == 20)
    #expect(try db.unreadCount(mangaID: try #require(frieren.id)) == 2)

    #expect(try db.categories().map(\.name) == ["Reading", "Favorites", "Empty"])
    #expect(try db.categoryNames(mangaID: try #require(frieren.id)) == ["Reading", "Favorites"])
    #expect(try db.history().map(\.chapter.sourceChapterID) == ["ch-2", "ch-1"])

    let asura = try chapters(db, "asurascans_en::the-first-order")
    #expect(asura.map(\.number) == [10.5])
    #expect(try manga(db, "asurascans_en::the-first-order").status == .completed)
    #expect(try db.writer.read { try MangaRecord.fetchCount($0) } == 2)
}

@Test func encryptedBackupNeedsTheRightPassphrase() throws {
    let file = try Fixture.data("backup/backup_encrypted.json")
    let db = try AppDatabase.inMemory()
    #expect(Backup.needsPassphrase(file))
    #expect(!Backup.needsPassphrase(try Fixture.data("backup/backup_plain.json")))
    #expect(throws: BackupError.passphraseRequired) { try db.importBackup(file) }
    #expect(throws: BackupError.wrongPassphrase) { try db.importBackup(file, passphrase: "battery staple") }
    #expect(try db.writer.read { try MangaRecord.fetchCount($0) } == 0)

    let result = try db.importBackup(file, passphrase: "correct horse")
    #expect(result.mangaCount == 2 && result.chapterCount == 4)
    #expect(try manga(db, "mangadex_en_v5::a1b2").lastPage == 5)
}

@Test func reimportOnlyMovesProgressForward() throws {
    let db = try AppDatabase.inMemory()
    let file = try Fixture.data("backup/backup_plain.json")
    try db.importBackup(file)
    let rows = try chapters(db, "mangadex_en_v5::a1b2")
    // Read further locally, then import the older backup again.
    let later = try #require(local("2025-07-01T10:00:00"))
    try db.saveProgress(chapterID: try #require(rows[2].id), page: 3, finished: true, at: later)
    try db.importBackup(file)

    let after = try chapters(db, "mangadex_en_v5::a1b2")
    #expect(after.count == 3)
    #expect(after.map(\.isRead) == [true, false, true])
    #expect(after[2].readAt == later)
    let frieren = try manga(db, "mangadex_en_v5::a1b2")
    #expect(frieren.lastChapterID == "ch-2.5")
    #expect(frieren.lastReadAt == later)
    #expect(try db.categories().count == 3)
}

@Test func legacyBackups() throws {
    let db = try AppDatabase.inMemory()
    let sealed = Data(#"{"enc":true,"iv":"AAAAAAAAAAAAAAAAAAAAAA==","data":"AAAA"}"#.utf8)
    #expect(throws: BackupError.legacyEncrypted) { try db.importBackup(sealed) }
    #expect(BackupError.legacyEncrypted.errorDescription?.contains("fresh backup") == true)

    // A bare v1 payload whose readChapters count as read.
    let bare = Data(#"""
    {"version":1,"manga":[{"sourceKey":"old::b","title":"Old","readChapters":[{"sourceChapterId":"c1"}]}]}
    """#.utf8)
    try db.importBackup(bare)
    #expect(try chapters(db, "old::b").map(\.isRead) == [true])
}

@Test func invalidBackupsWriteNothing() throws {
    let db = try AppDatabase.inMemory()
    let cases = [
        #"{"version":2,"manga":[]}"#,
        #"{"manga":[]}"#,
        #"{"version":1}"#,
        #"{"version":1,"manga":[{"sourceKey":"a::1","title":"A"},{"sourceKey":""}]}"#,
        #"{"version":1,"manga":[{"sourceKey":"a::1","chapters":[{"sourceChapterId":"c","lastPageRead":-1}]}]}"#,
        #"{"version":1,"manga":[{"sourceKey":"a::1","chapters":[{"sourceChapterId":"c","isRead":"yes"}]}]}"#,
        #"{"v":2,"enc":"rot13"}"#,
        "not json",
    ]
    for text in cases {
        #expect(throws: BackupError.self, "\(text)") { try db.importBackup(Data(text.utf8)) }
    }
    #expect(try db.writer.read { try MangaRecord.fetchCount($0) } == 0)
}
