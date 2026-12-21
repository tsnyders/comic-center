import Foundation
import GRDB
import Testing
@testable import YomiCore

/// Any JSON value, to compare files by content rather than by bytes.
private indirect enum JSON: Decodable, Equatable {
    case null, bool(Bool), number(Double), string(String), array([JSON]), object([String: JSON])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSON].self))
        }
    }

    subscript(key: String) -> JSON? {
        if case .object(let object) = self { object[key] } else { nil }
    }

    var keys: Set<String> {
        if case .object(let object) = self { Set(object.keys) } else { [] }
    }
}

private func headerLine(_ file: Data) -> String {
    String(decoding: file.prefix { $0 != UInt8(ascii: "\n") }, as: UTF8.self)
}

private func payload(_ file: Data, passphrase: String? = nil) throws -> JSON {
    try JSONDecoder().decode(JSON.self, from: try Backup.payload(file, passphrase: passphrase))
}

private func at(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

/// A library with every field the backup carries, a removed chapter, an unknown source,
/// reading directions, an empty category and a cached title that is not in the library.
private func makeLibrary() throws -> AppDatabase {
    let db = try AppDatabase.inMemory()
    try db.writer.write { db in
        for name in ["Reading", "Later", "Empty"] { _ = try CategoryRecord.findOrCreate(db, name: name) }

        var frieren = MangaRecord(
            sourceID: "mangadex_en_v5", sourceMangaID: "a1b2", title: "Frieren",
            coverURL: URL(string: "https://uploads.mangadex.org/covers/a1b2/c.jpg"),
            url: URL(string: "https://mangadex.org/title/a1b2"), author: "Kanehito Yamada",
            artist: "Tsukasa Abe", description: "After the hero party wins.", genres: ["Adventure", "Fantasy"],
            status: .ongoing, inLibrary: true, dateAdded: at(1_740_000_000), updatedAt: at(1_760_000_000),
            lastChapterID: "ch-2", lastChapterNumber: 2, lastPage: 4, lastReadAt: at(1_750_000_600),
            readingMode: .rightToLeft)
        try frieren.insert(db)
        try frieren.addToCategories(db, names: ["Reading", "Later"])
        let frierenID = try #require(frieren.id)
        var read = ChapterRecord(
            mangaID: frierenID, sourceChapterID: "ch-1", title: "Chapter 1", number: 1, volume: 1,
            scanlator: "Group", language: "en", uploadDate: at(1_704_412_800), isRead: true,
            lastPageRead: 17, pageCount: 18, readAt: at(1_750_000_000))
        var partial = ChapterRecord(
            mangaID: frierenID, sourceChapterID: "ch-2", title: "Chapter 2", number: 2,
            lastPageRead: 4, pageCount: 20, readAt: at(1_750_000_600))
        var removed = ChapterRecord(
            mangaID: frierenID, sourceChapterID: "ch-2.5", title: "Extra", number: 2.5, isRemoved: true)
        try read.insert(db)
        try partial.insert(db)
        try removed.insert(db)

        var unknown = MangaRecord(
            sourceID: "some_future_source", sourceMangaID: "x/9", title: "Unknown Source Title",
            status: .hiatus, inLibrary: true, dateAdded: at(1_745_000_000), readingMode: .vertical)
        try unknown.insert(db)
        var chapter = ChapterRecord(
            mangaID: try #require(unknown.id), sourceChapterID: "c1", title: "", number: 1, isRead: true)
        try chapter.insert(db)

        var cached = MangaRecord(sourceID: "mangadex_en_v5", sourceMangaID: "zz", title: "Only browsed")
        try cached.insert(db)
    }
    return db
}

private struct Snapshot: Equatable {
    var categories: [String]
    var manga: [MangaRecord]
    var mangaCategories: [[String]]
    var chapters: [[ChapterRecord]]
}

/// The library minus what a backup does not carry: row ids, `updatedAt`, and the chapter
/// fields a refresh fills in (url, dateFetched, isRemoved).
private func snapshot(_ database: AppDatabase) throws -> Snapshot {
    let manga = try database.writer.read { db in
        try MangaRecord.filter(Column("inLibrary") == true).order(Column("sourceKey")).fetchAll(db)
    }
    var result = Snapshot(categories: try database.categories().map(\.name), manga: [], mangaCategories: [], chapters: [])
    for title in manga {
        let id = try #require(title.id)
        var plain = title
        plain.id = nil
        plain.updatedAt = nil
        result.manga.append(plain)
        result.mangaCategories.append(try database.categoryNames(mangaID: id))
        let chapters = try database.writer.read { db in
            try ChapterRecord.filter(Column("mangaID") == id).order(Column("sourceChapterID")).fetchAll(db)
        }
        result.chapters.append(chapters.map { (chapter: ChapterRecord) -> ChapterRecord in
            var plain = chapter
            plain.id = nil
            plain.mangaID = 0
            plain.url = nil
            plain.dateFetched = nil
            plain.isRemoved = false
            return plain
        })
    }
    return result
}

@Test func exportOfAnAndroidLibraryMatchesTheAndroidFile() throws {
    let android = try Fixture.data("backup/backup_plain.json")
    let db = try AppDatabase.inMemory()
    try db.importBackup(android)

    let file = try db.exportBackup()
    #expect(headerLine(file) == headerLine(android))
    let mac = try payload(file)
    let original = try payload(android)
    #expect(mac.keys == original.keys)
    #expect(mac["version"] == original["version"] && mac["app"] == original["app"])
    #expect(mac["categories"] == original["categories"])
    // Every title and chapter, key for key and value for value.
    #expect(mac["manga"] == original["manga"])
    if case .object = try #require(mac["settings"]) {} else { Issue.record("settings is not an object") }
    if case .string(let created) = try #require(mac["createdAt"]) {
        #expect(created.wholeMatch(of: /\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}/) != nil)
    } else {
        Issue.record("createdAt is not text")
    }
}

@Test func encryptionMatchesAndroidByteForByte() throws {
    let android = try Fixture.data("backup/backup_encrypted.json")
    let header = try JSONDecoder().decode([String: JSON].self, from: Data(headerLine(android).utf8))
    guard case .string(let salt) = header["salt"], case .string(let iv) = header["iv"] else {
        Issue.record("fixture header lacks salt or iv")
        return
    }
    let plain = try Backup.payload(android, passphrase: "correct horse")
    let file = try Backup.encode(
        plain, passphrase: "correct horse",
        salt: try #require(Data(base64Encoded: salt)), iv: try #require(Data(base64Encoded: iv)))
    #expect(file == android)
}

@Test func plainExportRoundTripsThroughTheImporter() throws {
    let library = try makeLibrary()
    let file = try library.exportBackup()
    #expect(headerLine(file) == #"{"v":2,"enc":"none"}"#)
    #expect(!Backup.needsPassphrase(file))
    let settings = try payload(file)["settings"]
    #expect(settings == .object([
        "reader.direction.manga.mangadex_en_v5::a1b2": .number(1),
        "reader.direction.manga.some_future_source::x/9": .number(2),
    ]))

    let restored = try AppDatabase.inMemory()
    let result = try restored.importBackup(file)
    #expect(result == BackupImportResult(
        mangaCount: 2, chapterCount: 4, readChapterCount: 2, categories: ["Reading", "Later", "Empty"]))
    #expect(try snapshot(restored) == snapshot(library))
    #expect(try restored.history().map(\.chapter.sourceChapterID) == ["ch-2", "ch-1"])
}

@Test func passphraseExportRoundTripsAndRejectsAWrongPassphrase() throws {
    let library = try makeLibrary()
    let file = try library.exportBackup(passphrase: "open sesame")
    #expect(Backup.needsPassphrase(file))
    let header = try JSONDecoder().decode([String: JSON].self, from: Data(headerLine(file).utf8))
    #expect(Set(header.keys) == ["v", "enc", "salt", "iter", "iv"])
    #expect(header["v"] == .number(2) && header["iter"] == .number(100_000))
    #expect(header["enc"] == .string("pbkdf2-aes256-cbc"))
    for key in ["salt", "iv"] {
        guard case .string(let text) = header[key] else { Issue.record("no \(key)"); continue }
        #expect(Data(base64Encoded: text)?.count == 16)
    }

    let restored = try AppDatabase.inMemory()
    #expect(throws: BackupError.passphraseRequired) { try restored.importBackup(file) }
    #expect(throws: BackupError.wrongPassphrase) { try restored.importBackup(file, passphrase: "open sesam") }
    #expect(try restored.writer.read { try MangaRecord.fetchCount($0) } == 0)
    try restored.importBackup(file, passphrase: "open sesame")
    #expect(try snapshot(restored) == snapshot(library))
}

@Test func emptyPassphraseExportsPlain() throws {
    let file = try makeLibrary().exportBackup(passphrase: "")
    #expect(headerLine(file) == #"{"v":2,"enc":"none"}"#)
}

@Test func backupFileNameIsAndroidsLocalMinuteStamp() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 9, minute: 5)))
    #expect(LocalBackups.fileName(for: date) == "yomi_backup_20261219_0905.json")
}

@Test func savingKeepsTheNewestThreeAndLeavesOtherFiles() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: folder) }
    let backups = LocalBackups(folder: folder)
    #expect(try backups.list().isEmpty)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data("keep me".utf8).write(to: folder.appending(path: "notes.json"))

    let start = at(1_766_000_000)
    // Saved out of order: pruning goes by the date in the name.
    for minutes in [30.0, 10, 50, 20, 40] {
        try backups.save(Data("{}".utf8), now: start.addingTimeInterval(minutes * 60))
    }
    let names = try backups.list().map(\.lastPathComponent)
    let expected = [50.0, 40, 30].map { (minutes: Double) -> String in
        LocalBackups.fileName(for: start.addingTimeInterval(minutes * 60))
    }
    #expect(names == expected)
    #expect(FileManager.default.fileExists(atPath: folder.appending(path: "notes.json").path))
}
