import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import GRDB
import Testing
@testable import YomiCore

private func syncFixture(_ name: String) throws -> SyncFile {
    try JSONDecoder().decode(SyncFile.self, from: Fixture.data("sync/\(name)"))
}

private func chapter(
    _ id: String, read: Bool? = nil, readAt: Int64? = nil, page: Int? = nil, pageAt: Int64? = nil
) -> SyncChapter {
    SyncChapter(sourceChapterId: id, isRead: read, readAt: readAt, lastPageRead: page, pageAt: pageAt)
}

private func manga(
    inLibrary: Bool? = nil, libraryAt: Int64? = nil, categories: [String]? = nil, categoriesAt: Int64? = nil,
    chapters: [SyncChapter]? = nil
) -> SyncManga {
    SyncManga(
        sourceKey: "mangadex::berserk", inLibrary: inLibrary, libraryAt: libraryAt,
        categories: categories, categoriesAt: categoriesAt, chapters: chapters)
}

private let t0: Int64 = 1_766_200_000_000

// MARK: - File format

@Suite struct SyncFileFormatTests {
    @Test func specExampleDecodesAndRoundTrips() throws {
        let file = try syncFixture("spec_example.json")
        #expect(file.v == 1 && file.platform == "mac" && file.writtenAt == 1_766_215_000_000)
        #expect(file.categories == [SyncCategory(name: "Manga", exists: true, order: 0, at: 1_766_210_000_000)])
        let title = try #require(file.manga?.first)
        #expect(title.sourceKey == "mangadex::abc-123" && title.sourceMangaId == "abc-123")
        #expect(title.inLibrary == true && title.libraryAt == 1_766_200_000_000 && title.categories == ["Manga"])
        let first = try #require(title.chapters?.first)
        #expect(first.number == 1 && first.isRead == true && first.readAt == 1_766_214_000_000)
        #expect(first.lastPageRead == 0 && first.pageAt == 1_766_213_000_000)

        let encoded = try JSONEncoder().encode(file)
        #expect(try JSONDecoder().decode(SyncFile.self, from: encoded) == file)
    }

    @Test func missingAndUnknownKeysAreAccepted() throws {
        let data = Data(#"{"v":1,"later":{"x":1},"manga":[{"sourceKey":"a::b","extra":[1],"chapters":[{}]}]}"#.utf8)
        let file = try JSONDecoder().decode(SyncFile.self, from: data)
        #expect(file.deviceId == nil && file.categories == nil)
        let title = try #require(file.manga?.first)
        #expect(title.sourceKey == "a::b" && title.inLibrary == nil && title.chapters == [SyncChapter()])
        // Unknown keys are dropped: the phone fixture carries one.
        #expect(try syncFixture("phone.json").manga?.count == 3)
    }

    @Test func writtenFileMatchesTheSpecShape() throws {
        let db = try AppDatabase.inMemory()
        try db.writer.write { (db: Database) in
            var title = MangaRecord(sourceID: "mangadex", sourceMangaID: "abc-123", title: "Berserk", inLibrary: true)
            try title.insert(db)
            var one = ChapterRecord(mangaID: title.id!, sourceChapterID: "c1", title: "One", number: 1, isRead: true)
            try one.insert(db)
            var two = ChapterRecord(mangaID: title.id!, sourceChapterID: "c2", title: "Two", number: 2)
            try two.insert(db)
        }
        let data = try db.syncFileData(deviceId: "dev", now: Date(timeIntervalSince1970: 1_766_215_000))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["v"] as? Int == 1 && object["platform"] as? String == "mac")
        #expect(object["writtenAt"] as? Int64 == 1_766_215_000_000)
        let titles = try #require(object["manga"] as? [[String: Any]])
        #expect(titles.first?["sourceKey"] as? String == "mangadex::abc-123")
        #expect(titles.first?["sourceMangaId"] as? String == "abc-123")
        // Only chapters with progress or a change time.
        let chapters = try #require(titles.first?["chapters"] as? [[String: Any]])
        #expect(chapters.map { (c: [String: Any]) in c["sourceChapterId"] as? String } == ["c1"] as [String?])
    }
}

// MARK: - Merge rule

@Suite struct SyncMergeRuleTests {
    @Test func newerTimeWinsPerGroup() {
        let a = manga(inLibrary: true, libraryAt: t0, chapters: [chapter("1", read: true, readAt: t0 + 5, page: 3, pageAt: t0)])
        let b = manga(inLibrary: false, libraryAt: t0 + 1, chapters: [chapter("1", read: false, readAt: t0, page: 9, pageAt: t0 + 9)])
        let merged = a.merged(with: b)
        #expect(merged.inLibrary == false && merged.libraryAt == t0 + 1)
        let c = merged.chapters?.first
        #expect(c?.isRead == true && c?.readAt == t0 + 5)
        #expect(c?.lastPageRead == 9 && c?.pageAt == t0 + 9)
    }

    @Test func tiesAreBrokenTheSameWayFromBothSides() {
        let a = manga(inLibrary: false, libraryAt: t0, categories: ["B"], categoriesAt: t0,
                      chapters: [chapter("1", read: false, readAt: t0, page: 2, pageAt: t0)])
        let b = manga(inLibrary: true, libraryAt: t0, categories: ["A", "C"], categoriesAt: t0,
                      chapters: [chapter("1", read: true, readAt: t0, page: 5, pageAt: t0)])
        for merged in [a.merged(with: b), b.merged(with: a)] {
            #expect(merged.inLibrary == true)
            // ["B"] is larger JSON text than ["A","C"].
            #expect(merged.categories == ["B"])
            #expect(merged.chapters?.first?.isRead == true && merged.chapters?.first?.lastPageRead == 5)
        }
    }

    @Test func missingGroupsCarryNoInformation() {
        let a = manga(inLibrary: true, libraryAt: t0, categories: ["X"], categoriesAt: t0)
        let b = manga(chapters: [chapter("1", page: 4, pageAt: t0)])
        let merged = a.merged(with: b)
        #expect(merged.inLibrary == true && merged.categories == ["X"])
        #expect(merged.chapters?.first?.isRead == nil && merged.chapters?.first?.lastPageRead == 4)
        // A value without its time counts as time 0 and loses to any timed one.
        let untimed = manga(inLibrary: false)
        #expect(untimed.merged(with: manga(inLibrary: true, libraryAt: 1)).inLibrary == true)
    }

    @Test func mergingIsIdempotentAndOrderIndependent() {
        let a = manga(inLibrary: true, libraryAt: t0, categories: ["X"], categoriesAt: t0 + 3,
                      chapters: [chapter("1", read: true, readAt: t0 + 1), chapter("2", page: 3, pageAt: t0)])
        let b = manga(inLibrary: false, libraryAt: t0 + 2, chapters: [chapter("2", read: true, readAt: t0 + 4)])
        let c = manga(categories: [], categoriesAt: t0 + 3, chapters: [chapter("3", page: 1, pageAt: t0 + 5)])
        let ab = a.merged(with: b)
        #expect(ab.merged(with: b) == ab)
        #expect(a.merged(with: a) == a)
        let left = ab.merged(with: c)
        let right = c.merged(with: b).merged(with: a)
        #expect(left.inLibrary == right.inLibrary && left.libraryAt == right.libraryAt)
        #expect(left.categories == right.categories && left.categoriesAt == right.categoriesAt)
        let sortedLeft = (left.chapters ?? []).sorted { (x: SyncChapter, y: SyncChapter) in x.sourceChapterId! < y.sourceChapterId! }
        let sortedRight = (right.chapters ?? []).sorted { (x: SyncChapter, y: SyncChapter) in x.sourceChapterId! < y.sourceChapterId! }
        #expect(sortedLeft == sortedRight)
    }

    @Test func categoryEntriesTieOnExistsThenOrder() {
        let kept = SyncCategory(name: "A", exists: true, order: 1, at: t0)
        let removed = SyncCategory(name: "A", exists: false, order: 5, at: t0)
        #expect(SyncMerge.categories([[removed], [kept]]) == [kept])
        #expect(SyncMerge.categories([[kept], [removed]]) == [kept])
        let later = SyncCategory(name: "A", exists: true, order: 4, at: t0)
        #expect(SyncMerge.categories([[kept], [later]]) == [later])
        // A newer removal wins.
        let newer = SyncCategory(name: "A", exists: false, order: 0, at: t0 + 1)
        #expect(SyncMerge.categories([[kept], [newer]]) == [newer])
    }
}

// MARK: - Database

/// A Mac library: Berserk (mangadex::berserk) with chapters b1–b3 in the category "Dropped".
private func macLibrary() throws -> (AppDatabase, Int64) {
    let db = try AppDatabase.inMemory()
    let id = try db.writer.write { (db: Database) -> Int64 in
        var title = MangaRecord(sourceID: "mangadex", sourceMangaID: "berserk", title: "Berserk", inLibrary: true,
                                dateAdded: SyncTime.date(t0))
        try title.insert(db)
        let id = title.id!
        try db.execute(sql: "UPDATE manga SET libraryAt = ?, categoriesAt = ? WHERE id = ?", arguments: [t0, t0 - 100_000_000, id])
        for (n, chapterID) in ["b1", "b2", "b3"].enumerated() {
            var record = ChapterRecord(mangaID: id, sourceChapterID: chapterID, title: "Ch", number: Double(n + 1))
            try record.insert(db)
        }
        try db.execute(sql: "UPDATE chapter SET lastPageRead = 2, pageAt = ? WHERE sourceChapterID = 'b2'", arguments: [t0 + 75_000_000])
        try db.execute(sql: "UPDATE chapter SET isRead = 1, readStateAt = ? WHERE sourceChapterID = 'b3'", arguments: [t0 + 90_000_000])
        try title.addToCategories(db, names: ["Dropped"])
        try db.execute(sql: "UPDATE category SET changedAt = ? WHERE name = 'Dropped'", arguments: [t0 - 100_000_000])
        return id
    }
    return (db, id)
}

private func chapterRow(_ db: AppDatabase, _ id: String) throws -> Row? {
    try db.writer.read { (db: Database) in try Row.fetchOne(db, sql: "SELECT * FROM chapter WHERE sourceChapterID = ?", arguments: [id]) }
}

@Suite struct SyncDatabaseTests {
    @Test func twoDeviceFilesMergeIntoTheLibrary() throws {
        let (db, berserk) = try macLibrary()
        let files = [try syncFixture("phone.json"), try syncFixture("tablet.json")]
        #expect(try db.mergeSync(files))

        // Categories: "Dropped" was removed on the phone after it was made here; "Seinen" is new.
        let names = try db.categories().map(\CategoryRecord.name)
        #expect(names.sorted() == ["Manga", "Seinen"])
        #expect(try db.categoryNames(mangaID: berserk) == ["Manga", "Seinen"])
        let tombstone = try db.writer.read { (db: Database) in try Int64.fetchOne(db, sql: "SELECT at FROM category_tombstone WHERE name = 'Dropped'") }
        #expect(tombstone == 1_766_290_000_000)

        // Chapters keep the remote times.
        let b1 = try #require(try chapterRow(db, "b1"))
        #expect(b1["isRead"] as Bool == true && b1["readStateAt"] as Int64 == 1_766_280_000_000)
        let b2 = try #require(try chapterRow(db, "b2"))
        #expect(b2["isRead"] as Bool == true && b2["readStateAt"] as Int64 == 1_766_307_000_000)
        #expect(b2["lastPageRead"] as Int == 7 && b2["pageAt"] as Int64 == 1_766_281_000_000)
        let b3 = try #require(try chapterRow(db, "b3"))
        #expect(b3["isRead"] as Bool == true && b3["readStateAt"] as Int64 == t0 + 90_000_000)
        // Continue Reading moves to the chapter read last elsewhere.
        let resume = try db.writer.read { (db: Database) in try MangaRecord.fetchOne(db, key: berserk) }
        #expect(resume?.lastChapterID == "b2" && resume?.lastPage == 7)

        // Vagabond is in the phone's library only: created as restore does.
        let vagabond = try db.writer.read { (db: Database) in
            try MangaRecord.filter(Column("sourceKey") == "mangadex::vagabond").fetchOne(db)
        }
        #expect(vagabond?.inLibrary == true && vagabond?.author == "Inoue Takehiko" && vagabond?.title == "Vagabond")
        #expect(vagabond?.dateAdded == SyncTime.date(1_766_260_000_000))
        #expect(try db.categoryNames(mangaID: vagabond!.id!) == ["Manga"])
        // A title read once on the phone and never added is not created.
        #expect(try db.writer.read { (db: Database) in try MangaRecord.filter(Column("sourceKey") == "mangadex::notkept").fetchCount(db) } == 0)

        // Merging the same files again changes nothing.
        #expect(try db.mergeSync(files) == false)
        #expect(try db.mergeSync(files.reversed()) == false)
    }

    @Test func pendingChaptersApplyWhenARefreshListsThem() throws {
        let (db, berserk) = try macLibrary()
        try db.mergeSync([try syncFixture("phone.json")])
        let pending = try db.writer.read { (db: Database) in
            try String.fetchAll(db, sql: "SELECT sourceChapterID FROM sync_pending_chapter WHERE mangaID = ?", arguments: [berserk])
        }
        #expect(pending == ["b9"])
        // Still in this device's file, so it is passed on.
        let own = try db.syncFile(deviceId: "mac")
        let entry = own.manga?.first { (m: SyncManga) in m.sourceKey == "mangadex::berserk" }
        #expect(entry?.chapters?.contains { (c: SyncChapter) in c.sourceChapterId == "b9" && c.isRead == true } == true)

        let ids = ["b1", "b2", "b3", "b9"]
        let chapters = ids.indices.map { (i: Int) in ChapterInfo(id: ids[i], title: "Ch", number: Double(i + 1)) }
        _ = try db.writer.write { (db: Database) in
            try AppDatabase.merge(db, detail: MangaDetail(id: "berserk", title: "Berserk"), chapters: chapters, into: berserk, at: Date())
        }
        let b9 = try #require(try chapterRow(db, "b9"))
        #expect(b9["isRead"] as Bool == true && b9["readStateAt"] as Int64 == 1_766_282_000_000)
        #expect(try db.writer.read { (db: Database) in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_pending_chapter WHERE mangaID = ?", arguments: [berserk]) } == 0)
    }

    @Test func localChangesWinWhenNewerAndConcurrentEditsMergePerGroup() throws {
        let (db, _) = try macLibrary()
        // Here: b3 read at t0+90M. Remote: b3 unread earlier, but a newer page.
        let remote = SyncFile(v: 1, deviceId: "phone", manga: [manga(chapters: [
            chapter("b3", read: false, readAt: t0 + 10, page: 12, pageAt: t0 + 95_000_000),
        ])])
        #expect(try db.mergeSync([remote]))
        let b3 = try #require(try chapterRow(db, "b3"))
        #expect(b3["isRead"] as Bool == true && b3["readStateAt"] as Int64 == t0 + 90_000_000)
        #expect(b3["lastPageRead"] as Int == 12 && b3["pageAt"] as Int64 == t0 + 95_000_000)
    }

    @Test func removalTombstonesTravel() async throws {
        let (db, berserk) = try macLibrary()
        try await db.removeFromLibrary(mangaID: berserk, at: SyncTime.date(t0 + 1_000))
        let own = try db.syncFile(deviceId: "mac")
        let entry = try #require(own.manga?.first)
        #expect(entry.inLibrary == false && entry.libraryAt == t0 + 1_000 && entry.categoriesAt == t0 + 1_000)

        // An older add elsewhere does not bring it back; a newer one does.
        #expect(try db.mergeSync([SyncFile(v: 1, manga: [manga(inLibrary: true, libraryAt: t0 + 500)])]) == false)
        #expect(try db.mergeSync([SyncFile(v: 1, manga: [manga(inLibrary: true, libraryAt: t0 + 2_000)])]))
        #expect(try await db.writer.read { (db: Database) in try MangaRecord.fetchOne(db, key: berserk) }?.inLibrary == true)
    }

    @Test func legacyKeysMapToMacSources() throws {
        let db = try AppDatabase.inMemory()
        let legacy = SyncManga(
            sourceKey: "tachiyomi:6247824327199706550::/series/dungeon-odyssey", sourceMangaId: "/series/dungeon-odyssey",
            title: "Dungeon Odyssey", inLibrary: true, libraryAt: t0,
            chapters: [SyncChapter(sourceChapterId: "/series/dungeon-odyssey/chapter/148", number: 148, isRead: true, readAt: t0)])
        #expect(try db.mergeSync([SyncFile(v: 1, manga: [legacy])]))
        let title = try #require(try db.writer.read { (db: Database) in try MangaRecord.fetchOne(db, sql: "SELECT * FROM manga") })
        #expect(title.sourceKey == "asurascans_en::dungeon-odyssey" && title.sourceID == "asurascans_en")
        let file = try db.syncFile(deviceId: "mac")
        #expect(file.manga?.first?.sourceKey == "asurascans_en::dungeon-odyssey")
        #expect(file.manga?.first?.chapters?.first?.sourceChapterId == "dungeon-odyssey::148::148")
        // A key that is not the composite form is not a title.
        #expect(try db.mergeSync([SyncFile(v: 1, manga: [SyncManga(sourceKey: "mangadex", sourceMangaId: "x", inLibrary: true)])]) == false)
    }

    @Test func localChangesRecordTheirTime() async throws {
        let (db, berserk) = try macLibrary()
        let b1 = try #require(try chapterRow(db, "b1"))
        let b1ID: Int64 = b1["id"]
        let at = SyncTime.date(t0 + 7_000)
        try await db.setRead(true, chapterIDs: [b1ID], at: at)
        #expect(try chapterRow(db, "b1")?["readStateAt"] as Int64? == t0 + 7_000)
        // Already read: the time stays.
        try await db.setRead(true, chapterIDs: [b1ID], at: SyncTime.date(t0 + 9_000))
        #expect(try chapterRow(db, "b1")?["readStateAt"] as Int64? == t0 + 7_000)

        try db.saveProgress(chapterID: b1ID, page: 4, finished: false, at: SyncTime.date(t0 + 10_000))
        #expect(try chapterRow(db, "b1")?["pageAt"] as Int64? == t0 + 10_000)
        try await db.setRead(false, chapterIDs: [b1ID], at: SyncTime.date(t0 + 11_000))
        let unread = try #require(try chapterRow(db, "b1"))
        #expect(unread["readStateAt"] as Int64 == t0 + 11_000 && unread["pageAt"] as Int64 == t0 + 11_000)

        let manga = try #require(try db.categories().first)
        try await db.setCategory(manga.id!, contains: false, mangaID: berserk, at: SyncTime.date(t0 + 12_000))
        let categoriesAt = try await db.writer.read { (db: Database) in try Int64.fetchOne(db, sql: "SELECT categoriesAt FROM manga") }
        #expect(categoriesAt == t0 + 12_000)
        try await db.addToNewCategory(named: "Fresh", mangaID: berserk)
        let fresh = try await db.writer.read { (db: Database) in try Int64.fetchOne(db, sql: "SELECT changedAt FROM category WHERE name = 'Fresh'") }
        #expect((fresh ?? 0) > t0)
        #expect(try db.newestSyncChange() >= fresh ?? 0)
    }

    @Test func migrationV7BackfillsChangeTimes() throws {
        let queue = try DatabaseQueue()
        try AppDatabase.migrator.migrate(queue, upTo: "v6")
        try queue.write { (db: Database) in
            var title = MangaRecord(sourceID: "s", sourceMangaID: "m", title: "T", inLibrary: true, dateAdded: SyncTime.date(t0))
            try title.insert(db)
            var read = ChapterRecord(mangaID: title.id!, sourceChapterID: "r", title: "R", isRead: true, readAt: SyncTime.date(t0 + 1_000))
            try read.insert(db)
            var never = ChapterRecord(mangaID: title.id!, sourceChapterID: "n", title: "N")
            try never.insert(db)
            var removed = MangaRecord(sourceID: "s", sourceMangaID: "x", title: "X")
            try removed.insert(db)
        }
        let db = try AppDatabase(queue)
        let rows = try queue.read { (db: Database) in try Row.fetchAll(db, sql: "SELECT libraryAt, categoriesAt FROM manga ORDER BY id") }
        #expect(rows.map { (row: Row) in row["libraryAt"] as Int64 } == [t0, 0])
        #expect(rows.map { (row: Row) in row["categoriesAt"] as Int64 } == [t0, 0])
        #expect(try chapterRow(db, "r")?["readStateAt"] as Int64? == t0 + 1_000)
        #expect(try chapterRow(db, "n")?["readStateAt"] as Int64? == 0)
        #expect(try queue.read { (db: Database) in try db.tableExists("sync_pending_chapter") && db.tableExists("category_tombstone") })
    }
}

// MARK: - Full cycle

/// An in-memory Drive: the "Yomi Sync" folder and its files, served as the Drive API does.
private final class FakeDrive: @unchecked Sendable {
    struct File { var name: String; var data: Data; var modified: Int }
    private let lock = NSLock()
    private var files: [String: File] = [:]
    private var clock = 0
    private var nextID = 0

    func put(_ name: String, _ data: Data, id: String? = nil) {
        lock.withLock {
            clock += 1
            nextID += 1
            files[id ?? "f\(nextID)"] = File(name: name, data: data, modified: clock)
        }
    }

    func remove(named name: String) { lock.withLock { files = files.filter { (pair: (key: String, value: File)) in pair.value.name != name } } }
    func file(named name: String) -> File? { lock.withLock { files.values.first { (file: File) in file.name == name } } }
    var count: Int { lock.withLock { files.count } }

    private static func json(_ object: Any) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data() }
    private static let missing = (status: 404, headers: [String: String](), body: Data(#"{"error":{"code":404,"errors":[{"reason":"notFound"}]}}"#.utf8))

    var route: FixtureTransport.Route {
        { [self] (request: URLRequest) in
            guard let url = request.url, url.host == "www.googleapis.com" else { return nil }
            let method = request.httpMethod ?? "GET"
            let path = url.path
            if method == "GET", path == "/drive/v3/files" {
                let q = request.query("q").first ?? ""
                if q.contains("name='Yomi Sync'") { return (200, [:], Self.json(["files": [["id": "syncFolder"]]])) }
                let listed = lock.withLock {
                    files.map { (pair: (key: String, value: File)) -> [String: String] in
                        ["id": pair.key, "name": pair.value.name,
                         "modifiedTime": String(format: "2026-12-20T10:%02d:00.000Z", pair.value.modified % 60)]
                    }
                }
                return (200, [:], Self.json(["files": listed]))
            }
            if method == "GET", path.hasPrefix("/drive/v3/files/") {
                let id = String(path.dropFirst("/drive/v3/files/".count))
                guard let file = lock.withLock({ files[id] }) else { return Self.missing }
                return (200, [:], file.data)
            }
            if method == "POST", path == "/upload/drive/v3/files" {
                let (name, content) = try Self.multipart(request)
                put(name, content)
                let id = lock.withLock { files.first { (pair: (key: String, value: File)) in pair.value.name == name }?.key ?? "" }
                return (200, [:], Self.json(["id": id]))
            }
            if method == "PATCH", path.hasPrefix("/upload/drive/v3/files/") {
                let id = String(path.dropFirst("/upload/drive/v3/files/".count))
                guard let file = lock.withLock({ files[id] }) else { return Self.missing }
                put(file.name, request.httpBody ?? Data(), id: id)
                return (200, [:], Self.json(["id": id]))
            }
            return nil
        }
    }

    /// The file name and contents of a multipart upload.
    static func multipart(_ request: URLRequest) throws -> (String, Data) {
        let type = request.value(forHTTPHeaderField: "Content-Type") ?? ""
        let boundary = String(type.split(separator: "=").last ?? "")
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        let parts = body.components(separatedBy: "--\(boundary)")
        func content(_ part: String) -> String {
            let start = part.range(of: "\r\n\r\n")?.upperBound ?? part.startIndex
            // "\r\n" is one Character.
            let text = String(part[start...])
            return text.hasSuffix("\r\n") ? String(text.dropLast()) : text
        }
        let metadata = try JSONSerialization.jsonObject(with: Data(content(parts[1]).utf8)) as? [String: Any]
        return (metadata?["name"] as? String ?? "", Data(content(parts[2]).utf8))
    }
}

@Suite struct SyncCycleTests {
    private func engine(_ db: AppDatabase, _ drive: FakeDrive) -> (SyncEngine, FixtureTransport) {
        let transport = FixtureTransport([route("/token", "drive/token.json"), drive.route])
        let account = GoogleAccount(
            credential: GoogleCredential(refreshToken: "1//saved", email: nil),
            save: { (_: GoogleCredential?) in },
            transport: { (request: URLRequest) in try await transport(request) })
        return (SyncEngine(drive: DriveClient(account: account), database: db), transport)
    }

    @Test func fullCycleWithTwoDeviceFiles() async throws {
        let (db, berserk) = try macLibrary()
        let drive = FakeDrive()
        drive.put("yomi-sync-phone-1.json", try Fixture.data("sync/phone.json"))
        drive.put("yomi-sync-tablet-2.json", try Fixture.data("sync/tablet.json"))
        drive.put("yomi-sync-future-3.json", try Fixture.data("sync/future.json"))
        drive.put("Yomi backup.yomibak", Data("not sync".utf8))
        let (engine, transport) = engine(db, drive)

        let first = try await engine.sync(SyncState(deviceId: "mac-1"), now: SyncTime.date(t0 + 200_000_000))
        #expect(first.merged && first.skipped == ["yomi-sync-future-3.json"])
        #expect(first.state.fileId != nil && first.state.seen.count == 3)
        // The v2 file was not applied.
        #expect(try await db.writer.read { (db: Database) in try MangaRecord.fetchOne(db, key: berserk) }?.inLibrary == true)
        let own = try #require(drive.file(named: "yomi-sync-mac-1.json"))
        let written = try JSONDecoder().decode(SyncFile.self, from: own.data)
        #expect(written.deviceId == "mac-1" && written.platform == "mac" && written.writtenAt == t0 + 200_000_000)
        #expect(Set(written.manga?.compactMap(\SyncManga.sourceKey) ?? []) == ["mangadex::berserk", "mangadex::vagabond"])
        #expect(written.categories?.contains(SyncCategory(name: "Dropped", exists: false, order: 2, at: 1_766_290_000_000)) == true)

        // Nothing changed: no downloads and no write.
        let before = transport.requests.count
        let second = try await engine.sync(first.state)
        #expect(second.merged == false && second.state == first.state)
        let methods = transport.requests.dropFirst(before).map { (r: URLRequest) in "\(r.httpMethod ?? "GET") \(r.url?.path ?? "")" }
        #expect(methods == ["GET /drive/v3/files", "GET /drive/v3/files"])

        // A local change is written with PATCH uploadType=media.
        let b3Row = try #require(try chapterRow(db, "b3"))
        let b1: Int64 = b3Row["id"]
        try await db.setRead(false, chapterIDs: [b1])
        let third = try await engine.sync(second.state)
        let patch = try #require(transport.requests.last)
        #expect(patch.httpMethod == "PATCH" && patch.query("uploadType") == ["media"])
        #expect(patch.url?.path == "/upload/drive/v3/files/\(third.state.fileId!)")
        #expect(third.state.fileId == first.state.fileId)

        // Its file was deleted in Drive: the next write creates it again.
        drive.remove(named: "yomi-sync-mac-1.json")
        try await db.setRead(true, chapterIDs: [b1])
        let fourth = try await engine.sync(third.state)
        #expect(fourth.state.fileId != third.state.fileId)
        #expect(drive.file(named: "yomi-sync-mac-1.json") != nil)
    }

    @Test func aNewDeviceAdoptsItsFileFromTheListing() async throws {
        let db = try AppDatabase.inMemory()
        let drive = FakeDrive()
        drive.put("yomi-sync-mac-1.json", Data(#"{"v":1,"deviceId":"mac-1"}"#.utf8))
        let (engine, _) = engine(db, drive)
        let result = try await engine.sync(SyncState(deviceId: "mac-1"))
        #expect(drive.count == 1 && result.state.fileId != nil)
    }
}
