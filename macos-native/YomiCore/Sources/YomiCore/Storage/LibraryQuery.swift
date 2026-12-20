import Foundation
import GRDB

/// One title on the Library screen: what a cover card, list row or continue card shows.
public struct LibraryEntry: Decodable, Sendable, Hashable, Identifiable, FetchableRecord {
    public var id: Int64
    public var title: String
    public var sourceID: String
    public var coverURL: URL?
    public var dateAdded: Date?
    public var lastReadAt: Date?
    public var lastChapterID: String?
    public var lastChapterNumber: Double?
    public var chapterCount: Int
    public var unreadCount: Int

    public var readCount: Int { chapterCount - unreadCount }
}

/// The orders the Library offers; each has its natural direction.
public enum LibrarySort: String, CaseIterable, Sendable, Hashable {
    /// A to Z.
    case title
    /// Most recently read first; never-read titles last.
    case lastRead
    /// Newest in the library first.
    case dateAdded
    /// Most unread chapters first.
    case unreadCount
}

/// What the Library grid shows: a category (nil = All), order, filters and title search.
public struct LibraryQuery: Sendable, Hashable {
    public var categoryID: Int64?
    public var sort: LibrarySort
    public var unreadOnly: Bool
    /// Only titles with at least one finished chapter download.
    public var downloadedOnly: Bool
    /// Case-insensitive substring of the title; blank means no search.
    public var search: String

    public init(
        categoryID: Int64? = nil, sort: LibrarySort = .title, unreadOnly: Bool = false, downloadedOnly: Bool = false,
        search: String = ""
    ) {
        self.categoryID = categoryID
        self.sort = sort
        self.unreadOnly = unreadOnly
        self.downloadedOnly = downloadedOnly
        self.search = search
    }
}

/// Everything the Library screen draws, read in one transaction so the parts agree.
public struct LibraryPage: Sendable, Hashable {
    /// Titles matching the query, in its order.
    public var items: [LibraryEntry]
    /// Recently read titles with unread chapters, newest first; ignores the query.
    public var continueReading: [LibraryEntry]
    /// The category chips, in display order.
    public var categories: [CategoryRecord]

    public init(items: [LibraryEntry] = [], continueReading: [LibraryEntry] = [], categories: [CategoryRecord] = []) {
        self.items = items
        self.continueReading = continueReading
        self.categories = categories
    }
}

extension AppDatabase {
    /// How many continue-reading cards the Library shows.
    public static let continueReadingLimit = 8

    /// The Library screen for `query`, now.
    public func libraryPage(_ query: LibraryQuery) throws -> LibraryPage {
        try writer.read { try Self.libraryPage($0, query: query) }
    }

    /// The Library screen for `query`, then again after every change to the tables it reads
    /// (an import, reading progress, removal). GRDB fetches off the main thread; values arrive
    /// on the iterating task.
    public func libraryPages(_ query: LibraryQuery) -> AsyncValueObservation<LibraryPage> {
        ValueObservation
            .tracking { try Self.libraryPage($0, query: query) }
            .removeDuplicates()
            .values(in: writer)
    }

    /// Marks every chapter of a title read. History (`readAt`) is left alone.
    public func markAllRead(mangaID: Int64, at date: Date = Date()) async throws {
        try await writer.write { db in
            try db.execute(
                sql: "UPDATE chapter SET isRead = 1, readStateAt = ? WHERE mangaID = ? AND isRead = 0",
                arguments: [SyncTime.ms(date), mangaID])
        }
    }

    /// Takes a title out of the library and out of its categories. The row and its chapters
    /// stay, so reading history and progress survive adding it back.
    public func removeFromLibrary(mangaID: Int64, at date: Date = Date()) async throws {
        let at = SyncTime.ms(date)
        try await writer.write { db in
            try db.execute(sql: """
                UPDATE manga SET libraryAt = CASE WHEN inLibrary THEN ? ELSE libraryAt END,
                    categoriesAt = CASE WHEN EXISTS (SELECT 1 FROM manga_category WHERE mangaID = manga.id)
                        THEN ? ELSE categoriesAt END,
                    inLibrary = 0
                WHERE id = ?
                """, arguments: [at, at, mangaID])
            try db.execute(sql: "DELETE FROM manga_category WHERE mangaID = ?", arguments: [mangaID])
        }
    }

    static func libraryPage(_ db: Database, query: LibraryQuery) throws -> LibraryPage {
        try LibraryPage(
            items: libraryItems(db, query: query),
            continueReading: continueReading(db, limit: continueReadingLimit),
            categories: CategoryRecord.order(Column("sortOrder"), Column("id")).fetchAll(db))
    }

    /// Counts come from correlated subqueries on chapter(mangaID, …), the unique key's index,
    /// so a large library costs one index range scan per title. Chapters the source removed
    /// are not counted.
    private static let itemColumns = """
        SELECT m.id, m.title, m.sourceID, m.coverURL, m.dateAdded, m.lastReadAt,
               m.lastChapterID, m.lastChapterNumber,
               (SELECT COUNT(*) FROM chapter c WHERE c.mangaID = m.id AND c.isRemoved = 0) AS chapterCount,
               (SELECT COUNT(*) FROM chapter c WHERE c.mangaID = m.id AND c.isRead = 0 AND c.isRemoved = 0) AS unreadCount
        FROM manga m
        """

    static func libraryItems(_ db: Database, query: LibraryQuery) throws -> [LibraryEntry] {
        var conditions = ["m.inLibrary = 1"]
        var arguments = StatementArguments()
        if let categoryID = query.categoryID {
            conditions.append("m.id IN (SELECT mangaID FROM manga_category WHERE categoryID = ?)")
            arguments += [categoryID]
        }
        let search = query.search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !search.isEmpty {
            conditions.append(#"m.title LIKE ? ESCAPE '\'"#)
            arguments += ["%" + likeEscaped(search) + "%"]
        }
        if query.unreadOnly {
            conditions.append("EXISTS (SELECT 1 FROM chapter c WHERE c.mangaID = m.id AND c.isRead = 0 AND c.isRemoved = 0)")
        }
        // Only this filter reads chapter_download, so without it download progress does not
        // refetch the library.
        if query.downloadedOnly {
            conditions.append("""
                EXISTS (SELECT 1 FROM chapter c JOIN chapter_download d ON d.chapterID = c.id
                        WHERE c.mangaID = m.id AND d.state = 'done')
                """)
        }
        let order = switch query.sort {
        case .title: "m.title COLLATE NOCASE, m.id"
        case .lastRead: "m.lastReadAt IS NULL, m.lastReadAt DESC, m.title COLLATE NOCASE, m.id"
        case .dateAdded: "m.dateAdded IS NULL, m.dateAdded DESC, m.title COLLATE NOCASE, m.id"
        case .unreadCount: "unreadCount DESC, m.title COLLATE NOCASE, m.id"
        }
        let sql = "\(itemColumns) WHERE \(conditions.joined(separator: " AND ")) ORDER BY \(order)"
        return try LibraryEntry.fetchAll(db, sql: sql, arguments: arguments)
    }

    static func continueReading(_ db: Database, limit: Int) throws -> [LibraryEntry] {
        try LibraryEntry.fetchAll(db, sql: """
            SELECT * FROM (\(itemColumns) WHERE m.inLibrary = 1 AND m.lastReadAt IS NOT NULL)
            WHERE unreadCount > 0
            ORDER BY lastReadAt DESC, id
            LIMIT ?
            """, arguments: [limit])
    }

    /// Escapes LIKE wildcards so a search for "100%" matches the text literally.
    static func likeEscaped(_ text: String) -> String {
        var out = ""
        for ch in text {
            if ch == "\\" || ch == "%" || ch == "_" { out.append("\\") }
            out.append(ch)
        }
        return out
    }
}
