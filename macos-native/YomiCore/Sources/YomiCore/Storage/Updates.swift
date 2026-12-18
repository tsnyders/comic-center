import Foundation
import GRDB

/// An Updates row: a chapter of a library title that a refresh found, with its title.
public struct NewChapterItem: Decodable, Sendable, Hashable, Identifiable, FetchableRecord {
    public var chapter: ChapterRecord
    public var manga: MangaRecord

    public var id: Int64 { chapter.id ?? 0 }
}

extension AppDatabase {
    /// How many new chapters Updates lists.
    public static let updatesLimit = 500

    /// New chapters of library titles, newest first, whose title contains `search`; then again
    /// after every change. A chapter is new when a refresh inserted it (`dateFetched`) after the
    /// title joined the library, so a title's first chapter list (fetched before Add to Library)
    /// and chapters from a backup (no `dateFetched`) are not listed.
    public func newChapters(search: String = "", limit: Int = updatesLimit) -> AsyncValueObservation<[NewChapterItem]> {
        ValueObservation
            .tracking { try Self.newChapters($0, search: search, limit: limit) }
            .removeDuplicates()
            .values(in: writer)
    }

    static func newChapters(_ db: Database, search: String, limit: Int) throws -> [NewChapterItem] {
        let manga = TableAlias()
        return try ChapterRecord
            .filter(Column("dateFetched") != nil && Column("isRemoved") == false)
            .including(required: ChapterRecord.manga.aliased(manga)
                .filter(Column("inLibrary") == true && titleContains(search)))
            .filter(manga[Column("dateAdded")] == nil || Column("dateFetched") > manga[Column("dateAdded")])
            .order(Column("dateFetched").desc, Column("number").desc, Column("id").desc)
            .limit(limit)
            .asRequest(of: NewChapterItem.self)
            .fetchAll(db)
    }
}
