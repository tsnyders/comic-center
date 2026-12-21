import Foundation
import GRDB

/// The app's SQLite database (GRDB). The schema lives in `migrator`.
public final class AppDatabase: Sendable {
    public let writer: any DatabaseWriter

    public init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    /// Opens (or creates) the database file at `url`, in WAL mode.
    public static func open(at url: URL) throws -> AppDatabase {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try AppDatabase(DatabasePool(path: url.path))
    }

    /// An empty in-memory database, for tests and previews.
    public static func inMemory() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue())
    }

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "manga") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("sourceKey", .text).notNull().unique()
                t.column("sourceID", .text).notNull()
                t.column("sourceMangaID", .text).notNull()
                t.column("title", .text).notNull()
                t.column("coverURL", .text)
                t.column("url", .text)
                t.column("author", .text)
                t.column("artist", .text)
                t.column("description", .text)
                t.column("genres", .jsonText).notNull().defaults(to: "[]")
                t.column("status", .text).notNull().defaults(to: "unknown")
                t.column("inLibrary", .boolean).notNull().defaults(to: false).indexed()
                t.column("dateAdded", .datetime)
                t.column("updatedAt", .datetime)
                t.column("lastChapterID", .text)
                t.column("lastChapterNumber", .double)
                t.column("lastPage", .integer).notNull().defaults(to: 0)
                t.column("lastReadAt", .datetime)
            }
            try db.create(table: "chapter") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("mangaID", .integer).notNull().references("manga", onDelete: .cascade)
                t.column("sourceChapterID", .text).notNull()
                t.column("title", .text).notNull()
                t.column("number", .double)
                t.column("volume", .double)
                t.column("scanlator", .text)
                t.column("language", .text)
                t.column("uploadDate", .datetime)
                t.column("url", .text)
                t.column("isRead", .boolean).notNull().defaults(to: false)
                t.column("lastPageRead", .integer).notNull().defaults(to: 0)
                t.column("pageCount", .integer).notNull().defaults(to: 0)
                t.column("readAt", .datetime).indexed()
                t.column("dateFetched", .datetime)
                t.uniqueKey(["mangaID", "sourceChapterID"])
            }
            try db.create(table: "category") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull().unique()
                t.column("sortOrder", .integer).notNull()
            }
            try db.create(table: "manga_category") { t in
                t.column("mangaID", .integer).notNull().references("manga", onDelete: .cascade)
                t.column("categoryID", .integer).notNull().indexed()
                    .references("category", onDelete: .cascade)
                t.primaryKey(["mangaID", "categoryID"])
            }
            try db.create(table: "source_setting") { t in
                t.column("sourceID", .text).notNull()
                t.column("key", .text).notNull()
                t.column("value", .jsonText).notNull()
                t.primaryKey(["sourceID", "key"])
            }
        }
        migrator.registerMigration("v2") { db in
            // A chapter the source no longer lists keeps its row and read state; it is flagged,
            // left out of unread counts, and cleared if the source lists it again.
            try db.alter(table: "chapter") { t in
                t.add(column: "isRemoved", .boolean).notNull().defaults(to: false)
            }
            // The reading direction chosen for a title; NULL follows the source's default.
            try db.alter(table: "manga") { t in
                t.add(column: "readingMode", .text)
            }
        }
        migrator.registerMigration("v3") { db in
            // Updates lists chapters by when a refresh first saw them. Chapters from a backup
            // have no date and stay out of the index.
            try db.create(
                index: "chapter_on_dateFetched", on: "chapter", columns: ["dateFetched"],
                condition: Column("dateFetched") != nil)
        }
        migrator.registerMigration("v4") { db in
            // Titles restored with old Tachiyomi source ids move to the Mac source for the same site.
            try LegacySource.migrate(db)
        }
        migrator.registerMigration("v5") { db in
            // Chapter downloads: the queue, and once `done`, the record that the pages are on disk.
            // Removing a title from the library leaves its downloads (deleting them is step 4).
            try db.create(table: "chapter_download") { t in
                t.primaryKey("chapterID", .integer).references("chapter", onDelete: .cascade)
                t.column("state", .text).notNull().defaults(to: "queued")
                t.column("pagesDone", .integer).notNull().defaults(to: 0)
                t.column("pagesTotal", .integer).notNull().defaults(to: 0)
                t.column("bytes", .integer).notNull().defaults(to: 0)
                t.column("error", .text)
                t.column("queuedAt", .datetime).notNull()
                // The place in line; `order` is an SQL keyword.
                t.column("position", .integer).notNull()
            }
            try db.create(
                index: "chapter_download_on_state_position", on: "chapter_download", columns: ["state", "position"])
        }
        migrator.registerMigration("v6") { db in
            // Clear Finished on the Downloads screen hides done rows from the queue; the files stay.
            try db.alter(table: "chapter_download") { t in
                t.add(column: "isCleared", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("v7") { db in
            // Reading sync (docs/sync-format.md): when each group last changed, in ms since 1970.
            // Data from before sync takes its date added / last read, so any real change wins.
            try db.alter(table: "manga") { t in
                t.add(column: "libraryAt", .integer).notNull().defaults(to: 0)
                t.add(column: "categoriesAt", .integer).notNull().defaults(to: 0)
            }
            try db.alter(table: "chapter") { t in
                // `readAt` already holds when a chapter was last opened (History).
                t.add(column: "readStateAt", .integer).notNull().defaults(to: 0)
                t.add(column: "pageAt", .integer).notNull().defaults(to: 0)
            }
            try db.alter(table: "category") { t in
                t.add(column: "changedAt", .integer).notNull().defaults(to: 0)
            }
            // Dates are stored as UTC text; julianday reads them.
            let ms = { (column: String) in "CAST(ROUND((julianday(\(column)) - 2440587.5) * 86400000) AS INTEGER)" }
            try db.execute(sql: """
                UPDATE manga SET libraryAt = \(ms("dateAdded")), categoriesAt = \(ms("dateAdded"))
                WHERE dateAdded IS NOT NULL
                """)
            try db.execute(sql: """
                UPDATE chapter SET readStateAt = \(ms("readAt")), pageAt = \(ms("readAt"))
                WHERE readAt IS NOT NULL
                """)
            for (table, column) in [("manga", "libraryAt"), ("manga", "categoriesAt"),
                                    ("chapter", "readStateAt"), ("chapter", "pageAt")] {
                try db.create(index: "\(table)_on_\(column)", on: table, columns: [column])
            }
            // A category another device deleted, kept so an older copy does not bring it back.
            try db.create(table: "category_tombstone") { t in
                t.primaryKey("name", .text)
                t.column("sortOrder", .integer).notNull()
                t.column("at", .integer).notNull()
            }
            // Another device's progress for a chapter not listed here yet; applied when a refresh adds it.
            try db.create(table: "sync_pending_chapter") { t in
                t.column("mangaID", .integer).notNull().references("manga", onDelete: .cascade)
                t.column("sourceChapterID", .text).notNull()
                t.column("number", .double)
                t.column("title", .text)
                t.column("isRead", .boolean)
                t.column("readAt", .integer)
                t.column("lastPageRead", .integer)
                t.column("pageAt", .integer)
                t.primaryKey(["mangaID", "sourceChapterID"])
            }
        }
        migrator.registerMigration("v8") { db in
            // MangaTown joined the mapped legacy sources; titles v4 left alone move now.
            try LegacySource.migrate(db)
        }
        return migrator
    }
}
