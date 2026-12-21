import Foundation
import GRDB
import Testing
@testable import YomiCore

// Shapes are copied from the user's real Android backup (yomi_backup_20261217_1105.json).

private let allManga = "tachiyomi:4709139914729853090"
private let asura = "tachiyomi:6247824327199706550"
private let mangaTaro = "tachiyomi:8358097306709528603"
private let mangaTown = "tachiyomi:2703831045012166262"

@Test func legacyMangaIDsMapToTheMacSources() {
    #expect(LegacySource.manga(sourceID: allManga, mangaID: "/manga/boMxbrZ8AB8H7qMvv/chainsaw-man") == .init(
        sourceID: "all_manga_en", mangaID: "boMxbrZ8AB8H7qMvv", url: URL(string: "https://allmanga.to/manga/boMxbrZ8AB8H7qMvv")))
    #expect(LegacySource.manga(sourceID: asura, mangaID: "/series/dungeon-odyssey") == .init(
        sourceID: "asurascans_en", mangaID: "dungeon-odyssey", url: URL(string: "https://asurascans.com/comics/dungeon-odyssey")))
    #expect(LegacySource.manga(sourceID: mangaTaro, mangaID: #"{"id":"156247","slug":"blame"}"#) == .init(
        sourceID: "mangataro_en", mangaID: "blame", url: URL(string: "https://mangataro.org/manga/blame")))
    let tsukihime = LegacySource.manga(
        sourceID: mangaTaro,
        mangaID: #"{"id":"364973","slug":"tsukihime%ef%bc%8da-piece-of-blue-glass-moon%ef%bc%8danthology-comic-star"}"#)
    #expect(tsukihime?.mangaID == "tsukihime－a-piece-of-blue-glass-moon－anthology-comic-star")
    #expect(tsukihime?.url?.absoluteString
        == "https://mangataro.org/manga/tsukihime%EF%BC%8Da-piece-of-blue-glass-moon%EF%BC%8Danthology-comic-star")

    #expect(LegacySource.manga(sourceID: mangaTown, mangaID: "/manga/tsuki_ga_michibiku_isekai_douchuu/") == .init(
        sourceID: "mangatown_en", mangaID: "tsuki_ga_michibiku_isekai_douchuu",
        url: URL(string: "https://www.mangatown.com/manga/tsuki_ga_michibiku_isekai_douchuu/")))
    #expect(LegacySource.manga(sourceID: mangaTown, mangaID: "/manga/a/c001/") == nil)
    #expect(LegacySource.manga(sourceID: "tachiyomi:2488379533137806105", mangaID: "/manga/tsuki_ga_michibiku_isekai_douchuu/") == nil)
    #expect(LegacySource.manga(sourceID: asura, mangaID: "/series/a/b") == nil)
    #expect(LegacySource.manga(sourceID: mangaTaro, mangaID: "not json") == nil)
}

@Test func legacyChapterIDsMapToTheMacSources() {
    func chapter(_ source: String, _ id: String) -> String? { LegacySource.chapterID(sourceID: source, chapterID: id) }
    #expect(chapter(allManga, "/read/boMxbrZ8AB8H7qMvv/chainsaw-man/chapter-231-sub") == "boMxbrZ8AB8H7qMvv|231")
    #expect(chapter(allManga, "/read/mRv3K23yp6AMasgYr/kage-no-jitsuryokusha-ni-naritakute-/chapter-76.1-sub")
        == "mRv3K23yp6AMasgYr|76.1")
    #expect(chapter(allManga, "/manga/BAaPmqouaMFtsHhYL/the-glutton/chapter-1-sub") == "BAaPmqouaMFtsHhYL|1")
    #expect(chapter(asura, "/series/dungeon-odyssey/chapter/148") == "dungeon-odyssey::148::148")
    #expect(chapter(asura, "/series/dungeon-odyssey/chapter/10.5") == "dungeon-odyssey::::10.5")
    #expect(chapter(mangaTaro, "/read/blame/ch3-156265") == "156265")
    #expect(chapter(mangaTaro, "/read/tsukihime－a-piece-of-blue-glass-moon－anthology-comic-star/ch10-5-364993") == "364993")
    #expect(chapter(allManga, "/read/boMxbrZ8AB8H7qMvv/chainsaw-man/chapter-231-raw") == nil)
    #expect(chapter(mangaTown, "/manga/tsuki_ga_michibiku_isekai_douchuu/c107.2/") == "tsuki_ga_michibiku_isekai_douchuu/c107.2")
    #expect(chapter(mangaTown, "/manga/x/v01/c001/") == "x/v01/c001")
    #expect(chapter(mangaTown, "/manga/x/c001/1.html") == nil)
}

// MARK: - Backup import

private func manga(_ db: AppDatabase, _ sourceKey: String) throws -> MangaRecord {
    try #require(try db.writer.read { try MangaRecord.filter(Column("sourceKey") == sourceKey).fetchOne($0) })
}

private func chapters(_ db: AppDatabase, _ sourceKey: String) throws -> [ChapterRecord] {
    let id = try manga(db, sourceKey).id
    return try db.writer.read { try ChapterRecord.filter(Column("mangaID") == id).order(Column("number")).fetchAll($0) }
}

@Test func backupImportMovesLegacyTitlesToTheMacSources() throws {
    let db = try AppDatabase.inMemory()
    let result = try db.importBackup(Fixture.data("backup/backup_legacy_tachiyomi.json"))
    #expect(result.mangaCount == 8)

    let keys = try db.writer.read { try String.fetchAll($0, sql: "SELECT sourceKey FROM manga ORDER BY sourceKey") }
    #expect(keys == [
        "all_manga_en::BAaPmqouaMFtsHhYL", "all_manga_en::boMxbrZ8AB8H7qMvv", "all_manga_en::mRv3K23yp6AMasgYr",
        "asurascans_en::dukedoms-legendary-prodigy", "asurascans_en::dungeon-odyssey",
        "mangataro_en::blame", "mangataro_en::tsukihime－a-piece-of-blue-glass-moon－anthology-comic-star",
        "mangatown_en::tsuki_ga_michibiku_isekai_douchuu",
    ])

    let chainsaw = try manga(db, "all_manga_en::boMxbrZ8AB8H7qMvv")
    #expect(chainsaw.sourceID == "all_manga_en" && chainsaw.sourceMangaID == "boMxbrZ8AB8H7qMvv")
    #expect(chainsaw.url?.absoluteString == "https://allmanga.to/manga/boMxbrZ8AB8H7qMvv")
    #expect(chainsaw.lastChapterID == "boMxbrZ8AB8H7qMvv|231" && chainsaw.lastPage == 14)
    let chainsawChapters = try chapters(db, chainsaw.sourceKey)
    #expect(chainsawChapters.map(\.sourceChapterID) == ["boMxbrZ8AB8H7qMvv|230", "boMxbrZ8AB8H7qMvv|231", "boMxbrZ8AB8H7qMvv|232"])
    #expect(chainsawChapters.map(\.isRead) == [true, true, false])
    #expect(try manga(db, "all_manga_en::mRv3K23yp6AMasgYr").lastChapterID == "mRv3K23yp6AMasgYr|76.1")

    let blame = try manga(db, "mangataro_en::blame")
    #expect(blame.lastChapterID == "156265" && blame.lastPage == 12)
    #expect(try chapters(db, blame.sourceKey).map(\.sourceChapterID) == ["156258", "156265", "156275"])

    let dungeon = try manga(db, "asurascans_en::dungeon-odyssey")
    #expect(try db.categoryNames(mangaID: try #require(dungeon.id)) == ["Manhua"])
    #expect(try chapters(db, dungeon.sourceKey).map(\.sourceChapterID)
        == ["dungeon-odyssey::147::147", "dungeon-odyssey::148::148"])

    let moon = try manga(db, "mangatown_en::tsuki_ga_michibiku_isekai_douchuu")
    #expect(moon.sourceMangaID == "tsuki_ga_michibiku_isekai_douchuu")
    #expect(moon.url?.absoluteString == "https://www.mangatown.com/manga/tsuki_ga_michibiku_isekai_douchuu/")
    #expect(try chapters(db, moon.sourceKey).allSatisfy { (row: ChapterRecord) -> Bool in
        row.sourceChapterID.hasPrefix("tsuki_ga_michibiku_isekai_douchuu/c") && !row.sourceChapterID.hasSuffix("/")
    })

    // Importing again changes nothing.
    try db.importBackup(Fixture.data("backup/backup_legacy_tachiyomi.json"))
    #expect(try db.writer.read { try MangaRecord.fetchCount($0) } == 8)
    #expect(try chapters(db, chainsaw.sourceKey).count == 3)
}

@Test func legacyBackupEntryMergesIntoARefreshedTitleByChapterNumber() throws {
    let db = try AppDatabase.inMemory()
    // The title as a refresh stored it: Asura's API gives old chapters a uuid.
    try db.writer.write { db in
        var title = MangaRecord(sourceID: "asurascans_en", sourceMangaID: "dukedoms-legendary-prodigy", title: "Dukedom's Legendary Prodigy")
        try title.insert(db)
        let id = try #require(title.id)
        for (chapterID, number) in [("dukedoms-legendary-prodigy::0b5c8f2e-1111-4a50-84be-54a656def4e0::34", 34.0),
                                    ("dukedoms-legendary-prodigy::chapter-35::35", 35)] {
            var chapter = ChapterRecord(mangaID: id, sourceChapterID: chapterID, title: "Chapter \(Int(number))", number: number)
            try chapter.insert(db)
        }
    }
    try db.importBackup(Fixture.data("backup/backup_legacy_tachiyomi.json"))

    let title = try manga(db, "asurascans_en::dukedoms-legendary-prodigy")
    let rows = try chapters(db, title.sourceKey)
    #expect(rows.map(\.sourceChapterID) == [
        "dukedoms-legendary-prodigy::33::33",
        "dukedoms-legendary-prodigy::0b5c8f2e-1111-4a50-84be-54a656def4e0::34",
        "dukedoms-legendary-prodigy::chapter-35::35",
    ])
    #expect(rows[1].lastPageRead == 7)
    #expect(title.inLibrary)
    #expect(title.lastChapterID == "dukedoms-legendary-prodigy::0b5c8f2e-1111-4a50-84be-54a656def4e0::34")
    #expect(title.lastPage == 7)
}

// MARK: - Migration v4

private func date(_ text: String) -> Date { Date.iso8601(text, defaultZone: .current)! }

/// A database at v3 holding legacy rows the way the old import stored them.
private func legacyDatabase() throws -> DatabaseQueue {
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v3")
    try queue.write { db in
        func title(_ source: String, _ mangaID: String, _ name: String, inLibrary: Bool = true,
                   resume: String? = nil, readAt: Date? = nil, lastPage: Int = 0,
                   categories: [String] = []) throws -> Int64 {
            var record = MangaRecord(
                sourceID: source, sourceMangaID: mangaID, title: name, url: URL(string: mangaID),
                inLibrary: inLibrary, dateAdded: date("2026-01-21T21:57:33"), lastChapterID: resume,
                lastPage: lastPage, lastReadAt: readAt)
            try record.insert(db)
            try record.addToCategories(db, names: categories)
            return try #require(record.id)
        }
        func chapter(_ mangaID: Int64, _ id: String, _ number: Double, read: Bool = false, page: Int = 0,
                     readAt: Date? = nil) throws {
            var record = ChapterRecord(
                mangaID: mangaID, sourceChapterID: id, title: "Chapter \(number)", number: number,
                isRead: read, lastPageRead: page, readAt: readAt)
            try record.insert(db)
        }

        // In place, with the two AllManga chapter path forms for one chapter.
        let chainsaw = try title(allManga, "/manga/boMxbrZ8AB8H7qMvv/chainsaw-man", "Chainsaw Man",
                                 resume: "/read/boMxbrZ8AB8H7qMvv/chainsaw-man/chapter-231-sub",
                                 readAt: date("2026-03-11T22:15:35"), lastPage: 14, categories: ["Reading"])
        try chapter(chainsaw, "/read/boMxbrZ8AB8H7qMvv/chainsaw-man/chapter-230-sub", 230, read: true, page: 14,
                    readAt: date("2026-03-10T20:00:00"))
        try chapter(chainsaw, "/read/boMxbrZ8AB8H7qMvv/chainsaw-man/chapter-231-sub", 231, page: 14,
                    readAt: date("2026-03-11T22:15:35"))
        try chapter(chainsaw, "/manga/boMxbrZ8AB8H7qMvv/chainsaw-man/chapter-231-sub", 231, read: true, page: 9,
                    readAt: date("2026-03-01T10:00:00"))

        // Into a title a refresh already stored under the new id.
        let native = try title("asurascans_en", "dungeon-odyssey", "Dungeon Odyssey", inLibrary: false)
        try chapter(native, "dungeon-odyssey::89af761e-d031-4a50-84be-54a656def4e0::148", 148)
        try chapter(native, "dungeon-odyssey::chapter-149::149", 149)
        let dungeon = try title(asura, "/series/dungeon-odyssey", "Dungeon Odyssey",
                                resume: "/series/dungeon-odyssey/chapter/148", readAt: date("2026-02-18T08:00:00"),
                                lastPage: 5, categories: ["Manhua"])
        try chapter(dungeon, "/series/dungeon-odyssey/chapter/147", 147, read: true, readAt: date("2026-02-17T08:00:00"))
        try chapter(dungeon, "/series/dungeon-odyssey/chapter/148", 148, read: true, page: 5,
                    readAt: date("2026-02-18T08:00:00"))

        let tsukihime = try title(
            mangaTaro, #"{"id":"364973","slug":"tsukihime%ef%bc%8da-piece-of-blue-glass-moon%ef%bc%8danthology-comic-star"}"#,
            "Tsukihime")
        try chapter(tsukihime, "/read/tsukihime－a-piece-of-blue-glass-moon－anthology-comic-star/ch11-364995", 11)

        let other = try title(mangaTown, "/manga/tsuki_ga_michibiku_isekai_douchuu/", "Tsuki ga Michibiku")
        try chapter(other, "/manga/tsuki_ga_michibiku_isekai_douchuu/c001/", 1, read: true)
    }
    return queue
}

@Test func migrationV4MovesLegacyTitlesAndKeepsReadState() throws {
    let db = try AppDatabase(try legacyDatabase())

    let keys = try db.writer.read { try String.fetchAll($0, sql: "SELECT sourceKey FROM manga ORDER BY id") }
    #expect(keys == [
        "all_manga_en::boMxbrZ8AB8H7qMvv", "asurascans_en::dungeon-odyssey",
        "mangataro_en::tsukihime－a-piece-of-blue-glass-moon－anthology-comic-star",
        "mangatown_en::tsuki_ga_michibiku_isekai_douchuu",
    ])

    let chainsaw = try manga(db, "all_manga_en::boMxbrZ8AB8H7qMvv")
    #expect(chainsaw.sourceID == "all_manga_en" && chainsaw.sourceMangaID == "boMxbrZ8AB8H7qMvv")
    #expect(chainsaw.url?.absoluteString == "https://allmanga.to/manga/boMxbrZ8AB8H7qMvv")
    #expect(chainsaw.lastChapterID == "boMxbrZ8AB8H7qMvv|231" && chainsaw.lastPage == 14)
    let chainsawChapters = try chapters(db, chainsaw.sourceKey)
    #expect(chainsawChapters.map(\.sourceChapterID) == ["boMxbrZ8AB8H7qMvv|230", "boMxbrZ8AB8H7qMvv|231"])
    #expect(chainsawChapters.map(\.isRead) == [true, true])
    #expect(chainsawChapters[1].lastPageRead == 14 && chainsawChapters[1].readAt == date("2026-03-11T22:15:35"))
    #expect(try db.categoryNames(mangaID: try #require(chainsaw.id)) == ["Reading"])

    let dungeon = try manga(db, "asurascans_en::dungeon-odyssey")
    #expect(dungeon.inLibrary && dungeon.dateAdded == date("2026-01-21T21:57:33"))
    #expect(dungeon.lastChapterID == "dungeon-odyssey::89af761e-d031-4a50-84be-54a656def4e0::148" && dungeon.lastPage == 5)
    let dungeonChapters = try chapters(db, dungeon.sourceKey)
    #expect(dungeonChapters.map(\.sourceChapterID) == [
        "dungeon-odyssey::147::147", "dungeon-odyssey::89af761e-d031-4a50-84be-54a656def4e0::148",
        "dungeon-odyssey::chapter-149::149",
    ])
    #expect(dungeonChapters.map(\.isRead) == [true, true, false])
    #expect(dungeonChapters[1].lastPageRead == 5 && dungeonChapters[1].readAt == date("2026-02-18T08:00:00"))
    #expect(try db.categoryNames(mangaID: try #require(dungeon.id)) == ["Manhua"])

    let tsukihime = try manga(db, "mangataro_en::tsukihime－a-piece-of-blue-glass-moon－anthology-comic-star")
    #expect(try chapters(db, tsukihime.sourceKey).map(\.sourceChapterID) == ["364995"])

    let other = try manga(db, "mangatown_en::tsuki_ga_michibiku_isekai_douchuu")
    #expect(try chapters(db, other.sourceKey).map(\.sourceChapterID) == ["tsuki_ga_michibiku_isekai_douchuu/c001"])
    #expect(try db.writer.read { try ChapterRecord.fetchCount($0) } == 7)
}

@Test func migrationV8MovesMangaTownTitlesThatV4LeftAlone() throws {
    // A database that ran v4 to v7 before MangaTown was mapped still holds the legacy row.
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v7")
    try queue.write { db in
        var record = MangaRecord(
            sourceID: mangaTown, sourceMangaID: "/manga/tsuki_ga_michibiku_isekai_douchuu/", title: "Tsuki ga Michibiku",
            inLibrary: true, lastChapterID: "/manga/tsuki_ga_michibiku_isekai_douchuu/c002/", lastPage: 3)
        try record.insert(db)
        var chapter = ChapterRecord(
            mangaID: try #require(record.id), sourceChapterID: "/manga/tsuki_ga_michibiku_isekai_douchuu/c002/",
            title: "Chapter 2", number: 2, isRead: true, lastPageRead: 3)
        try chapter.insert(db)
    }
    let db = try AppDatabase(queue)
    let title = try manga(db, "mangatown_en::tsuki_ga_michibiku_isekai_douchuu")
    #expect(title.inLibrary && title.lastChapterID == "tsuki_ga_michibiku_isekai_douchuu/c002" && title.lastPage == 3)
    let rows = try chapters(db, title.sourceKey)
    #expect(rows.map { (row: ChapterRecord) -> String in row.sourceChapterID } == ["tsuki_ga_michibiku_isekai_douchuu/c002"])
    #expect(rows.first?.isRead == true && rows.first?.lastPageRead == 3)
}
