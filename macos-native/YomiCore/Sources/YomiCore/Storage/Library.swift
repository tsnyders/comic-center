import Foundation
import GRDB

/// A History row: a chapter that was opened, with its title.
public struct HistoryItem: Decodable, Sendable, Hashable, FetchableRecord {
    public var chapter: ChapterRecord
    public var manga: MangaRecord
}

extension AppDatabase {
    /// Chapters opened at least once, newest first (the Dart History screen's query).
    public func history(limit: Int = 100) throws -> [HistoryItem] {
        try writer.read { db in
            try ChapterRecord
                .filter(Column("readAt") != nil)
                .including(required: ChapterRecord.manga)
                .order(Column("readAt").desc)
                .limit(limit)
                .asRequest(of: HistoryItem.self)
                .fetchAll(db)
        }
    }

    /// Records reading `page` of a chapter: updates the chapter's position, read state and
    /// History time (`readAt`) and the title's resume point. `finished` marks the chapter read;
    /// a read chapter stays read when it is read again. `pageCount`, when known, is stored
    /// for "Page 5 of 40".
    public func saveProgress(
        chapterID: Int64, page: Int, finished: Bool, pageCount: Int? = nil, at date: Date = Date()
    ) throws {
        try writer.write { db in
            guard var chapter = try ChapterRecord.fetchOne(db, key: chapterID),
                  var manga = try MangaRecord.fetchOne(db, key: chapter.mangaID)
            else { return }
            chapter.lastPageRead = max(page, 0)
            chapter.isRead = chapter.isRead || finished
            if let pageCount, pageCount > 0 { chapter.pageCount = pageCount }
            chapter.readAt = date
            try chapter.update(db)
            manga.lastChapterID = chapter.sourceChapterID
            manga.lastChapterNumber = chapter.number
            manga.lastPage = chapter.lastPageRead
            manga.lastReadAt = date
            try manga.update(db)
        }
    }

    /// Titles in the library.
    public func libraryCount() throws -> Int {
        try writer.read { db in try MangaRecord.filter(Column("inLibrary") == true).fetchCount(db) }
    }

    /// Unread chapters of a title, not counting chapters the source removed.
    public func unreadCount(mangaID: Int64) throws -> Int {
        try writer.read { db in
            try ChapterRecord
                .filter(Column("mangaID") == mangaID && Column("isRead") == false && Column("isRemoved") == false)
                .fetchCount(db)
        }
    }

    /// All categories in display order.
    public func categories() throws -> [CategoryRecord] {
        try writer.read { db in try CategoryRecord.order(Column("sortOrder"), Column("id")).fetchAll(db) }
    }

    /// Names of the categories a title is in, in display order.
    public func categoryNames(mangaID: Int64) throws -> [String] {
        try writer.read { db in
            try CategoryRecord
                .joining(required: CategoryRecord.hasMany(MangaCategoryRecord.self)
                    .filter(Column("mangaID") == mangaID))
                .order(Column("sortOrder"), Column("id"))
                .fetchAll(db)
                .map(\.name)
        }
    }
}

extension CategoryRecord {
    /// Returns the category named `name`, creating it at the end of the list if missing.
    static func findOrCreate(_ db: Database, name: String) throws -> CategoryRecord {
        if let existing = try CategoryRecord.filter(Column("name") == name).fetchOne(db) {
            return existing
        }
        let next = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(sortOrder) + 1, 0) FROM category") ?? 0
        var category = CategoryRecord(name: name, sortOrder: next)
        try category.insert(db)
        return category
    }
}

extension MangaRecord {
    /// Adds the title to each named category, creating missing ones; existing memberships stay.
    func addToCategories(_ db: Database, names: [String]) throws {
        guard let id else { return }
        for name in names where !name.isEmpty {
            let category = try CategoryRecord.findOrCreate(db, name: name)
            guard let categoryID = category.id else { continue }
            try MangaCategoryRecord(mangaID: id, categoryID: categoryID).insert(db, onConflict: .ignore)
        }
    }
}
