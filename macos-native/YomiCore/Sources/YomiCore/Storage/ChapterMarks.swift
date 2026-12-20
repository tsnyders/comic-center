import Foundation
import GRDB

extension TitleDetailPage {
    /// The chapter list as shown: optionally only unread chapters the source still lists,
    /// oldest or newest first.
    public func chapters(unreadOnly: Bool, newestFirst: Bool) -> [ChapterRecord] {
        let shown = unreadOnly ? chapters.filter { !$0.isRead && !$0.isRemoved } : chapters
        return newestFirst ? shown.reversed() : shown
    }
}

extension ChapterRecord {
    /// "Page 5 of 40" for a chapter opened but not finished; nil otherwise.
    /// `lastPageRead` is 0-based, as on Android.
    public var progressText: String? {
        guard !isRead, lastPageRead > 0 || readAt != nil else { return nil }
        let page = lastPageRead + 1
        return pageCount > 0 ? "Page \(min(page, pageCount)) of \(pageCount)" : "Page \(page)"
    }
}

extension AppDatabase {
    /// Marks chapters read or unread. Unread also clears the page reached, so the chapter
    /// starts again from the beginning; when it was read is kept for History.
    /// Changes record their time (ms) for sync.
    public func setRead(_ isRead: Bool, chapterIDs: [Int64], at date: Date = Date()) async throws {
        guard !chapterIDs.isEmpty else { return }
        let at = SyncTime.ms(date)
        try await writer.write { db in
            let ids = chapterIDs.map(String.init).joined(separator: ",")
            if isRead {
                try db.execute(
                    sql: "UPDATE chapter SET isRead = 1, readStateAt = ? WHERE id IN (\(ids)) AND isRead = 0",
                    arguments: [at])
            } else {
                try db.execute(sql: """
                    UPDATE chapter SET readStateAt = CASE WHEN isRead THEN ? ELSE readStateAt END,
                        pageAt = CASE WHEN lastPageRead != 0 THEN ? ELSE pageAt END,
                        isRead = 0, lastPageRead = 0
                    WHERE id IN (\(ids))
                    """, arguments: [at, at])
            }
        }
    }

    /// Marks every chapter before this one in reading order as read.
    public func markPreviousRead(chapterID: Int64, at date: Date = Date()) async throws {
        try await writer.write { db in
            guard let chapter = try ChapterRecord.fetchOne(db, key: chapterID) else { return }
            let ordered = try Int64.fetchAll(
                db, sql: "SELECT id FROM chapter WHERE mangaID = ? ORDER BY \(Self.readingOrder)",
                arguments: [chapter.mangaID])
            guard let index = ordered.firstIndex(of: chapterID), index > 0 else { return }
            let ids = ordered[..<index].map(String.init).joined(separator: ",")
            try db.execute(
                sql: "UPDATE chapter SET isRead = 1, readStateAt = ? WHERE id IN (\(ids)) AND isRead = 0",
                arguments: [SyncTime.ms(date)])
        }
    }
}
