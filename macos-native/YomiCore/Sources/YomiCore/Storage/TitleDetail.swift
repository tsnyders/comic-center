import Foundation
import GRDB

/// Everything the title screen draws, read in one transaction.
public struct TitleDetailPage: Sendable, Hashable {
    public var manga: MangaRecord
    /// Every stored chapter in reading order: lowest number first, unnumbered last.
    public var chapters: [ChapterRecord]
    /// All categories, for the library menu.
    public var categories: [CategoryRecord]
    /// The categories this title is in.
    public var categoryIDs: Set<Int64>

    public init(manga: MangaRecord, chapters: [ChapterRecord] = [], categories: [CategoryRecord] = [], categoryIDs: Set<Int64> = []) {
        self.manga = manga
        self.chapters = chapters
        self.categories = categories
        self.categoryIDs = categoryIDs
    }

    /// Chapters the source still lists.
    public var chapterCount: Int { chapters.count(where: { !$0.isRemoved }) }

    /// What the Continue button opens.
    public struct Resume: Sendable, Hashable {
        public var chapter: ChapterRecord
        /// Nothing has been read yet: the button says Start.
        public var isStart: Bool
    }

    /// Start: the first chapter, when no chapter has been read or opened.
    /// Continue: the last chapter read or opened if it is unfinished, else the next unread
    /// chapter after it, else that chapter again. Removed chapters are skipped. Nil without chapters.
    public var resume: Resume? {
        let available = chapters.filter { !$0.isRemoved }
        guard let first = available.first else { return nil }
        let touched = available.lastIndex { $0.isRead || $0.lastPageRead > 0 || $0.readAt != nil }
        let last = manga.lastChapterID.flatMap { id in available.firstIndex { $0.sourceChapterID == id } }
        guard let anchor = last ?? touched else { return Resume(chapter: first, isStart: true) }
        if !available[anchor].isRead { return Resume(chapter: available[anchor], isStart: false) }
        let next = available[(anchor + 1)...].first { !$0.isRead }
        return Resume(chapter: next ?? available[anchor], isStart: false)
    }
}

extension AppDatabase {
    /// The title screen now; nil when the row is gone.
    public func titleDetailPage(mangaID: Int64) throws -> TitleDetailPage? {
        try writer.read { try Self.titleDetailPage($0, mangaID: mangaID) }
    }

    /// The title screen, then again after every change to the tables it reads (a refresh,
    /// marking chapters, library and category changes). Values arrive on the iterating task.
    public func titleDetailPages(mangaID: Int64) -> AsyncValueObservation<TitleDetailPage?> {
        ValueObservation
            .tracking { try Self.titleDetailPage($0, mangaID: mangaID) }
            .removeDuplicates()
            .values(in: writer)
    }

    /// The order chapters are read in; "Mark Previous as Read" and Continue follow it.
    static let readingOrder = "number IS NULL, number, id"

    static func titleDetailPage(_ db: Database, mangaID: Int64) throws -> TitleDetailPage? {
        guard let manga = try MangaRecord.fetchOne(db, key: mangaID) else { return nil }
        let chapters = try ChapterRecord.fetchAll(
            db, sql: "SELECT * FROM chapter WHERE mangaID = ? ORDER BY \(readingOrder)", arguments: [mangaID])
        let categoryIDs = try Int64.fetchSet(
            db, sql: "SELECT categoryID FROM manga_category WHERE mangaID = ?", arguments: [mangaID])
        return TitleDetailPage(
            manga: manga, chapters: chapters,
            categories: try CategoryRecord.order(Column("sortOrder"), Column("id")).fetchAll(db),
            categoryIDs: categoryIDs)
    }

    /// Puts a title in the library; the first time also sets its date added.
    public func addToLibrary(mangaID: Int64, at date: Date = Date()) async throws {
        try await writer.write { db in
            try db.execute(
                sql: """
                    UPDATE manga SET libraryAt = CASE WHEN inLibrary THEN libraryAt ELSE ? END,
                        inLibrary = 1, dateAdded = COALESCE(dateAdded, ?) WHERE id = ?
                    """,
                arguments: [SyncTime.ms(date), date, mangaID])
        }
    }

    /// Adds a title to a category or takes it out.
    public func setCategory(_ categoryID: Int64, contains: Bool, mangaID: Int64, at date: Date = Date()) async throws {
        try await writer.write { db in
            if contains {
                try MangaCategoryRecord(mangaID: mangaID, categoryID: categoryID).insert(db, onConflict: .ignore)
            } else {
                try db.execute(
                    sql: "DELETE FROM manga_category WHERE mangaID = ? AND categoryID = ?", arguments: [mangaID, categoryID])
            }
            if db.changesCount > 0 {
                try db.execute(
                    sql: "UPDATE manga SET categoriesAt = ? WHERE id = ?", arguments: [SyncTime.ms(date), mangaID])
            }
        }
    }

    /// Creates a category at the end of the list (or finds the one with that name) and puts the title in it.
    public func addToNewCategory(named name: String, mangaID: Int64) async throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        try await writer.write { db in
            guard let manga = try MangaRecord.fetchOne(db, key: mangaID) else { return }
            try manga.addToCategories(db, names: [name])
            try db.execute(
                sql: "UPDATE manga SET categoriesAt = ? WHERE id = ?", arguments: [SyncTime.ms(Date()), mangaID])
        }
    }
}

extension ChapterRecord {
    /// The number as people write it: "142", "12.5"; nil without one.
    public var numberText: String? {
        guard let number, number.isFinite else { return nil }
        return number == number.rounded() && abs(number) < 1e15 ? String(Int64(number)) : String(number)
    }
}

extension MangaRecord {
    /// Asura Scans and WEBTOON publish long strips: vertical. Other sources default to
    /// right to left, as manga is read.
    public var defaultReadingMode: ReadingMode {
        ["asurascans_en", "webtoons_en"].contains(sourceID) ? .vertical : .rightToLeft
    }

    /// The direction the reader uses.
    public var effectiveReadingMode: ReadingMode {
        effectiveReadingMode(preferred: nil)
    }

    /// The direction the reader uses when the person picked a default for all
    /// titles: a title's own choice wins, then that default, then the source's.
    public func effectiveReadingMode(preferred: ReadingMode?) -> ReadingMode {
        readingMode ?? preferred ?? defaultReadingMode
    }
}

extension AppDatabase {
    /// Sets a title's reading direction; nil goes back to the source's default.
    public func setReadingMode(_ mode: MangaRecord.ReadingMode?, mangaID: Int64) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE manga SET readingMode = ? WHERE id = ?", arguments: [mode, mangaID])
        }
    }
}
