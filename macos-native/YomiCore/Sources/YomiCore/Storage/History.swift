import Foundation
import GRDB

extension HistoryItem: Identifiable {
    /// The chapter's row id: a chapter appears in History once.
    public var id: Int64 { chapter.id ?? 0 }
}

extension AppDatabase {
    /// How many chapters History lists; older ones are found by searching.
    public static let historyLimit = 500

    /// Chapters opened at least once, newest first, whose title contains `search`;
    /// then again after every change (the reader saving progress, an import, a removal).
    public func historyItems(search: String = "", limit: Int = historyLimit) -> AsyncValueObservation<[HistoryItem]> {
        ValueObservation
            .tracking { try Self.history($0, search: search, limit: limit) }
            .removeDuplicates()
            .values(in: writer)
    }

    static func history(_ db: Database, search: String, limit: Int) throws -> [HistoryItem] {
        try ChapterRecord
            .filter(Column("readAt") != nil)
            .including(required: ChapterRecord.manga.filter(titleContains(search)))
            .order(Column("readAt").desc, Column("id").desc)
            .limit(limit)
            .asRequest(of: HistoryItem.self)
            .fetchAll(db)
    }

    /// Takes one chapter out of History. Its read state and page stay.
    public func removeFromHistory(chapterID: Int64) async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE chapter SET readAt = NULL WHERE id = ?", arguments: [chapterID])
        }
    }

    /// Empties History. Read state, pages and each title's resume point stay.
    public func clearHistory() async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE chapter SET readAt = NULL WHERE readAt IS NOT NULL")
        }
    }

    /// A manga filter for a case-insensitive title search; blank matches everything.
    static func titleContains(_ search: String) -> SQLExpression {
        let search = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else { return true.sqlExpression }
        return Column("title").like("%" + likeEscaped(search) + "%", escape: "\\")
    }
}
