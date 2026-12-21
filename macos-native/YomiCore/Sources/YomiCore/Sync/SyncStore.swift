import Foundation
import GRDB

/// The database side of reading sync: this library as a sync file, and other devices' files
/// merged in (docs/sync-format.md). Change times live in the v7 columns: `manga.libraryAt`,
/// `manga.categoriesAt`, `chapter.readStateAt`, `chapter.pageAt`, `category.changedAt`,
/// plus `category_tombstone` and `sync_pending_chapter`.
extension AppDatabase {
    /// This library as this device's sync file: titles in the library, with progress or removed,
    /// their chapters with progress or a change time, and the category list with deletions.
    public func syncFile(deviceId: String, platform: String = "mac", now: Date = Date()) throws -> SyncFile {
        try writer.read { db in
            SyncFile(
                v: SyncFile.version, deviceId: deviceId, platform: platform, writtenAt: SyncTime.ms(now),
                categories: try Self.syncCategories(db),
                manga: try Self.syncTitles(db, filter: Self.syncedTitle).map(\.manga))
        }
    }

    /// The newest change time of any group, in ms; a sync writes this device's file when it passes
    /// the one last written.
    public func newestSyncChange() throws -> Int64 {
        try writer.read { db in try Int64.fetchOne(db, sql: Self.newestChangeSQL) ?? 0 }
    }

    /// The newest change time except page turns, as it moves, so the app can sync shortly after
    /// a change. Page turns wait for the regular cycle (docs/sync-format.md: debounced).
    public func syncChanges() -> AsyncValueObservation<Int64> {
        ValueObservation
            .tracking { (db: Database) -> Int64 in try Int64.fetchOne(db, sql: Self.newestNonPageChangeSQL) ?? 0 }
            .removeDuplicates()
            .values(in: writer)
    }

    /// Merges other devices' sync files in one transaction and returns true when anything here
    /// changed. Applied values keep the remote time. Titles in another library that are not here
    /// are created; progress for chapters not listed here waits in `sync_pending_chapter`.
    @discardableResult
    public func mergeSync(_ files: [SyncFile], now: Date = Date()) throws -> Bool {
        guard !files.isEmpty else { return false }
        // The rule is associative, so the remote files are merged with each other first.
        let categories = SyncMerge.categories(files.map { (file: SyncFile) in file.categories ?? [] })
        var keys: [String] = []
        var titles: [String: SyncTitle] = [:]
        for entry in files.flatMap({ (file: SyncFile) in file.manga ?? [] }) {
            guard let title = SyncTitle(entry) else { continue }
            if var current = titles[title.key] {
                current.manga = current.manga.merged(with: title.manga)
                current.mapped = current.mapped || title.mapped
                titles[title.key] = current
            } else {
                keys.append(title.key)
                titles[title.key] = title
            }
        }
        return try writer.write { db in
            var changed = try Self.mergeCategories(db, categories)
            for key in keys {
                guard let title = titles[key] else { continue }
                changed = try Self.mergeTitle(db, title, now: now) || changed
            }
            return changed
        }
    }

    // MARK: Reading

    static let newestChangeSQL = """
        SELECT MAX(t) FROM (
            SELECT MAX(libraryAt) AS t FROM manga UNION ALL SELECT MAX(categoriesAt) FROM manga
            UNION ALL SELECT MAX(readStateAt) FROM chapter UNION ALL SELECT MAX(pageAt) FROM chapter
            UNION ALL SELECT MAX(changedAt) FROM category UNION ALL SELECT MAX(at) FROM category_tombstone
            UNION ALL SELECT MAX(COALESCE(readAt, 0)) FROM sync_pending_chapter
            UNION ALL SELECT MAX(COALESCE(pageAt, 0)) FROM sync_pending_chapter)
        """

    static let newestNonPageChangeSQL = """
        SELECT MAX(t) FROM (
            SELECT MAX(libraryAt) AS t FROM manga UNION ALL SELECT MAX(categoriesAt) FROM manga
            UNION ALL SELECT MAX(readStateAt) FROM chapter
            UNION ALL SELECT MAX(changedAt) FROM category UNION ALL SELECT MAX(at) FROM category_tombstone
            UNION ALL SELECT MAX(COALESCE(readAt, 0)) FROM sync_pending_chapter)
        """

    static let chapterProgress = "(c.isRead OR c.lastPageRead > 0 OR c.readStateAt > 0 OR c.pageAt > 0)"

    /// Titles that go in the file: in the library, removed (a recorded library time), or with progress.
    static let syncedTitle = """
        m.inLibrary = 1 OR m.libraryAt > 0 OR m.categoriesAt > 0
        OR EXISTS (SELECT 1 FROM chapter c WHERE c.mangaID = m.id AND \(chapterProgress))
        OR EXISTS (SELECT 1 FROM sync_pending_chapter p WHERE p.mangaID = m.id)
        """

    static func syncCategories(_ db: Database) throws -> [SyncCategory] {
        let live = try Row.fetchAll(db, sql: "SELECT name, sortOrder, changedAt FROM category ORDER BY sortOrder, id")
            .map { (row: Row) in SyncCategory(name: row["name"], exists: true, order: row["sortOrder"], at: row["changedAt"]) }
        let deleted = try Row.fetchAll(db, sql: "SELECT name, sortOrder, at FROM category_tombstone ORDER BY name")
            .map { (row: Row) in SyncCategory(name: row["name"], exists: false, order: row["sortOrder"], at: row["at"]) }
        return live + deleted
    }

    /// Titles matching `filter` (SQL on `manga m`) as sync entries, with every group filled in.
    static func syncTitles(
        _ db: Database, filter: String, arguments: StatementArguments = StatementArguments()
    ) throws -> [(id: Int64, manga: SyncManga)] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT m.id, m.sourceKey, m.sourceMangaID, m.title, m.coverURL, m.url, m.author, m.artist,
                   m.inLibrary, m.libraryAt, m.categoriesAt
            FROM manga m WHERE \(filter) ORDER BY m.id
            """, arguments: arguments)
        guard !rows.isEmpty else { return [] }
        let ids = rows.map { (row: Row) -> String in String(row["id"] as Int64) }.joined(separator: ",")
        var categories: [Int64: [String]] = [:]
        for row in try Row.fetchAll(db, sql: """
            SELECT mc.mangaID, c.name FROM manga_category mc JOIN category c ON c.id = mc.categoryID
            WHERE mc.mangaID IN (\(ids)) ORDER BY c.sortOrder, c.id
            """) {
            categories[row["mangaID"], default: []].append(row["name"])
        }
        var chapters: [Int64: [SyncChapter]] = [:]
        for row in try Row.fetchAll(db, sql: """
            SELECT c.mangaID, c.sourceChapterID, c.number, c.title, c.isRead, c.readStateAt, c.lastPageRead, c.pageAt
            FROM chapter c WHERE c.mangaID IN (\(ids)) AND \(chapterProgress)
            ORDER BY c.mangaID, c.number IS NULL, c.number, c.id
            """) {
            chapters[row["mangaID"], default: []].append(SyncChapter(chapterRow: row))
        }
        for row in try Row.fetchAll(db, sql: """
            SELECT * FROM sync_pending_chapter WHERE mangaID IN (\(ids))
            ORDER BY mangaID, number IS NULL, number, sourceChapterID
            """) {
            chapters[row["mangaID"], default: []].append(SyncChapter(pendingRow: row))
        }
        return rows.map { (row: Row) in
            let id: Int64 = row["id"]
            return (id: id, manga: SyncManga(
                sourceKey: row["sourceKey"], sourceMangaId: row["sourceMangaID"], title: row["title"],
                coverUrl: row["coverURL"], sourceUrl: row["url"], author: row["author"], artist: row["artist"],
                inLibrary: row["inLibrary"], libraryAt: row["libraryAt"],
                categories: categories[id] ?? [], categoriesAt: row["categoriesAt"],
                chapters: chapters[id] ?? []))
        }
    }

    // MARK: Merging

    /// Applies the merged category list: newer entries create, reorder or delete categories here.
    static func mergeCategories(_ db: Database, _ remote: [SyncCategory]) throws -> Bool {
        guard !remote.isEmpty else { return false }
        let local = try syncCategories(db)
        var byName: [String: SyncCategory] = [:]
        for entry in local { if let name = entry.name { byName[name] = entry } }
        var changed = false
        for entry in SyncMerge.categories([local, remote]) {
            guard let name = entry.name, entry != byName[name] else { continue }
            let at = entry.at ?? 0
            let order = entry.order ?? 0
            if entry.exists == true {
                try db.execute(sql: "DELETE FROM category_tombstone WHERE name = ?", arguments: [name])
                if byName[name]?.exists == true {
                    try db.execute(
                        sql: "UPDATE category SET sortOrder = ?, changedAt = ? WHERE name = ?", arguments: [order, at, name])
                } else {
                    try db.execute(
                        sql: "INSERT INTO category (name, sortOrder, changedAt) VALUES (?, ?, ?)", arguments: [name, order, at])
                }
            } else {
                // Memberships go with the category, as a delete on the other device does.
                try db.execute(sql: "DELETE FROM category WHERE name = ?", arguments: [name])
                try db.execute(
                    sql: "INSERT OR REPLACE INTO category_tombstone (name, sortOrder, at) VALUES (?, ?, ?)",
                    arguments: [name, order, at])
            }
            changed = true
        }
        return changed
    }

    /// Merges one remote title into its local row, creating the row when the title is in the
    /// other library and not here (from the file's metadata, as a backup restore does).
    static func mergeTitle(_ db: Database, _ remote: SyncTitle, now: Date) throws -> Bool {
        var changed = false
        var mangaID = try Int64.fetchOne(db, sql: "SELECT id FROM manga WHERE sourceKey = ?", arguments: [remote.key])
        if mangaID == nil {
            guard remote.manga.inLibrary == true else { return false }
            var created = MangaRecord(
                sourceID: remote.sourceID, sourceMangaID: remote.mangaID, title: remote.manga.title ?? "Unknown",
                coverURL: remote.manga.coverUrl.flatMap(URL.init(string:)),
                url: remote.manga.sourceUrl.flatMap(URL.init(string:)),
                author: remote.manga.author, artist: remote.manga.artist, updatedAt: now)
            created.sourceKey = remote.key
            try created.insert(db)
            mangaID = created.id
            changed = true
        }
        guard let mangaID,
              let local = try syncTitles(db, filter: "m.id = ?", arguments: [mangaID]).first?.manga
        else { return changed }
        let merged = local.merged(with: remote.manga)

        if merged.inLibrary != local.inLibrary || merged.libraryAt != local.libraryAt {
            let inLibrary = merged.inLibrary ?? false
            let at = merged.libraryAt ?? 0
            try db.execute(sql: """
                UPDATE manga SET inLibrary = ?, libraryAt = ?,
                    dateAdded = CASE WHEN ? THEN COALESCE(dateAdded, ?) ELSE dateAdded END
                WHERE id = ?
                """, arguments: [inLibrary, at, inLibrary, at > 0 ? SyncTime.date(at) : now, mangaID])
            changed = true
        }

        // Deleted categories are left out, so the same files compare equal on the next sync.
        let deleted = try Set(String.fetchAll(db, sql: "SELECT name FROM category_tombstone"))
        let names = (merged.categories ?? []).filter { (name: String) in !name.isEmpty && !deleted.contains(name) }
        let namesChanged = Set(names) != Set(local.categories ?? [])
        if namesChanged || merged.categoriesAt != local.categoriesAt {
            try db.execute(
                sql: "UPDATE manga SET categoriesAt = ? WHERE id = ?", arguments: [merged.categoriesAt ?? 0, mangaID])
            if namesChanged {
                try db.execute(sql: "DELETE FROM manga_category WHERE mangaID = ?", arguments: [mangaID])
                for name in names {
                    let category = try CategoryRecord.findOrCreate(db, name: name, changedAt: 0)
                    guard let categoryID = category.id else { continue }
                    try MangaCategoryRecord(mangaID: mangaID, categoryID: categoryID).insert(db, onConflict: .ignore)
                }
            }
            changed = true
        }

        let incoming = remote.manga.chapters ?? []
        guard !incoming.isEmpty else { return changed }
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM chapter WHERE mangaID = ?", arguments: [mangaID])
        var byID: [String: Row] = [:]
        var byNumber: [Double: [Row]] = [:]
        for row in rows {
            byID[row["sourceChapterID"]] = row
            if let number = row["number"] as Double? { byNumber[number, default: []].append(row) }
        }
        let incomingIDs = Set(incoming.compactMap(\.sourceChapterId))
        var pending: [String: SyncChapter] = [:]
        for row in try Row.fetchAll(db, sql: "SELECT * FROM sync_pending_chapter WHERE mangaID = ?", arguments: [mangaID]) {
            pending[row["sourceChapterID"]] = SyncChapter(pendingRow: row)
        }
        var resume: ResumeCandidate?
        for chapter in incoming {
            guard let id = chapter.sourceChapterId, !id.isEmpty else { continue }
            var target = byID[id]
            // A legacy entry's chapter ids may differ from a refresh's: match a unique number, as restore does.
            if target == nil, remote.mapped, let number = chapter.number, let same = byNumber[number],
               same.count == 1, !incomingIDs.contains(same[0]["sourceChapterID"]) {
                target = same[0]
            }
            if let target {
                let (applied, candidate) = try applyChapter(db, row: target, remote: chapter)
                changed = applied || changed
                if let candidate, candidate.at > (resume?.at ?? 0) { resume = candidate }
            } else {
                let local = pending[id] ?? SyncChapter(sourceChapterId: id)
                let merged = local.merged(with: chapter)
                guard merged != local, merged.isRead != nil || merged.lastPageRead != nil else { continue }
                try db.execute(sql: """
                    INSERT OR REPLACE INTO sync_pending_chapter
                        (mangaID, sourceChapterID, number, title, isRead, readAt, lastPageRead, pageAt)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [mangaID, id, merged.number, merged.title, merged.isRead, merged.readAt,
                                     merged.lastPageRead, merged.pageAt])
                changed = true
            }
        }
        if let resume { try moveResumePoint(db, mangaID: mangaID, to: resume) }
        return changed
    }

    /// Applies progress waiting in `sync_pending_chapter` to chapters a refresh has now listed.
    static func applyPendingSync(_ db: Database, mangaID: Int64) throws {
        let waiting = try Row.fetchAll(db, sql: "SELECT * FROM sync_pending_chapter WHERE mangaID = ?", arguments: [mangaID])
        guard !waiting.isEmpty else { return }
        var resume: ResumeCandidate?
        for pendingRow in waiting {
            let id: String = pendingRow["sourceChapterID"]
            guard let row = try Row.fetchOne(
                db, sql: "SELECT * FROM chapter WHERE mangaID = ? AND sourceChapterID = ?", arguments: [mangaID, id])
            else { continue }
            let (_, candidate) = try applyChapter(db, row: row, remote: SyncChapter(pendingRow: pendingRow))
            if let candidate, candidate.at > (resume?.at ?? 0) { resume = candidate }
            try db.execute(
                sql: "DELETE FROM sync_pending_chapter WHERE mangaID = ? AND sourceChapterID = ?", arguments: [mangaID, id])
        }
        if let resume { try moveResumePoint(db, mangaID: mangaID, to: resume) }
    }

    struct ResumeCandidate {
        var chapterID: String
        var number: Double?
        var page: Int
        var at: Int64
    }

    /// Merges a remote chapter into a stored one. Returns whether it changed, and the chapter as a
    /// resume point when remote reading was applied (History also shows it then).
    private static func applyChapter(
        _ db: Database, row: Row, remote: SyncChapter
    ) throws -> (changed: Bool, resume: ResumeCandidate?) {
        let local = SyncChapter(chapterRow: row)
        let merged = local.merged(with: remote)
        let rowID: Int64 = row["id"]
        var changed = false
        var readingAt: Int64 = 0
        if merged.readDiffers(from: local) {
            try db.execute(
                sql: "UPDATE chapter SET isRead = ?, readStateAt = ? WHERE id = ?",
                arguments: [merged.isRead ?? false, merged.readAt ?? 0, rowID])
            if merged.isRead == true { readingAt = merged.readAt ?? 0 }
            changed = true
        }
        if merged.pageDiffers(from: local) {
            try db.execute(
                sql: "UPDATE chapter SET lastPageRead = ?, pageAt = ? WHERE id = ?",
                arguments: [max(merged.lastPageRead ?? 0, 0), merged.pageAt ?? 0, rowID])
            if (merged.lastPageRead ?? 0) > 0 { readingAt = max(readingAt, merged.pageAt ?? 0) }
            changed = true
        }
        guard readingAt > 0 else { return (changed, nil) }
        let date = SyncTime.date(readingAt)
        try db.execute(
            sql: "UPDATE chapter SET readAt = ? WHERE id = ? AND (readAt IS NULL OR readAt < ?)",
            arguments: [date, rowID, date])
        let candidate = ResumeCandidate(
            chapterID: row["sourceChapterID"], number: row["number"],
            page: max(merged.lastPageRead ?? 0, 0), at: readingAt)
        return (changed, candidate)
    }

    /// Points the title's resume (Continue Reading) at a chapter read elsewhere, when that is newer.
    private static func moveResumePoint(_ db: Database, mangaID: Int64, to resume: ResumeCandidate) throws {
        let date = SyncTime.date(resume.at)
        try db.execute(sql: """
            UPDATE manga SET lastChapterID = ?, lastChapterNumber = ?, lastPage = ?, lastReadAt = ?
            WHERE id = ? AND (lastReadAt IS NULL OR lastReadAt < ?)
            """, arguments: [resume.chapterID, resume.number, resume.page, date, mangaID, date])
    }
}

/// A remote title under its local identity: its sourceKey, the backup's composite
/// `"{sourceId}::{mangaId}"` (docs/sync-format.md; `sourceMangaId` is informational), moved to
/// its Mac source when it carries a legacy Tachiyomi id, as the backup import does (`LegacySource`).
struct SyncTitle {
    var key: String
    var sourceID: String
    var mangaID: String
    /// A legacy id was mapped; chapter ids were mapped too and also match by number.
    var mapped: Bool
    var manga: SyncManga

    init?(_ entry: SyncManga) {
        guard let rawKey = entry.sourceKey, let separator = rawKey.range(of: "::"),
              separator.lowerBound > rawKey.startIndex, separator.upperBound < rawKey.endIndex
        else { return nil }
        key = rawKey
        var sourceID = String(rawKey[..<separator.lowerBound])
        var mangaID = String(rawKey[separator.upperBound...])
        manga = entry
        mapped = false
        if let legacy = LegacySource.manga(sourceID: sourceID, mangaID: mangaID) {
            let oldSource = sourceID
            key = legacy.sourceKey
            sourceID = legacy.sourceID
            mangaID = legacy.mangaID
            manga.sourceUrl = legacy.url?.absoluteString ?? manga.sourceUrl
            manga.chapters = manga.chapters?.map { (chapter: SyncChapter) -> SyncChapter in
                var chapter = chapter
                chapter.sourceChapterId = chapter.sourceChapterId.map { (id: String) -> String in
                    LegacySource.chapterID(sourceID: oldSource, chapterID: id) ?? id
                }
                return chapter
            }
            mapped = true
        }
        self.sourceID = sourceID
        self.mangaID = mangaID
        manga.sourceKey = key
        manga.sourceMangaId = mangaID
    }
}

extension SyncChapter {
    /// From a `chapter` row: the read group is `isRead` / `readStateAt`.
    init(chapterRow row: Row) {
        self.init(
            sourceChapterId: row["sourceChapterID"], number: row["number"], title: row["title"],
            isRead: row["isRead"], readAt: row["readStateAt"], lastPageRead: row["lastPageRead"], pageAt: row["pageAt"])
    }

    init(pendingRow row: Row) {
        self.init(
            sourceChapterId: row["sourceChapterID"], number: row["number"], title: row["title"],
            isRead: row["isRead"], readAt: row["readAt"], lastPageRead: row["lastPageRead"], pageAt: row["pageAt"])
    }
}
