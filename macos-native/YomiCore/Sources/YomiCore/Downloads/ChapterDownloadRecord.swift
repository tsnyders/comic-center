import Foundation
import GRDB

/// One chapter in the download queue (schema v5). The same row says the chapter is
/// downloaded once its state is `done`; deleting the download deletes the row.
public struct ChapterDownloadRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "chapter_download"

    /// Nested so the name cannot clash with a system type.
    public enum State: String, Codable, Sendable, CaseIterable {
        case queued, downloading, paused, failed, done
    }

    public var chapterID: Int64
    public var state: State
    public var pagesDone: Int
    public var pagesTotal: Int
    public var bytes: Int64
    /// Why the download failed; nil otherwise.
    public var error: String?
    public var queuedAt: Date
    /// The place in line: lower goes first.
    public var position: Int64

    public init(
        chapterID: Int64, state: State = .queued, pagesDone: Int = 0, pagesTotal: Int = 0, bytes: Int64 = 0,
        error: String? = nil, queuedAt: Date, position: Int64
    ) {
        self.chapterID = chapterID
        self.state = state
        self.pagesDone = pagesDone
        self.pagesTotal = pagesTotal
        self.bytes = bytes
        self.error = error
        self.queuedAt = queuedAt
        self.position = position
    }

    /// 0…1; 0 until the page count is known.
    public var progress: Double {
        pagesTotal > 0 ? min(Double(pagesDone) / Double(pagesTotal), 1) : 0
    }
}

extension ChapterDownloadRecord.State: DatabaseValueConvertible {}

extension AppDatabase {
    /// Every download in line order, then again after each change (progress included).
    public func chapterDownloads() -> AsyncValueObservation<[ChapterDownloadRecord]> {
        ValueObservation
            .tracking { try ChapterDownloadRecord.order(Column("position")).fetchAll($0) }
            .removeDuplicates()
            .values(in: writer)
    }

    public func chapterDownload(chapterID: Int64) throws -> ChapterDownloadRecord? {
        try writer.read { try ChapterDownloadRecord.fetchOne($0, key: chapterID) }
    }
}
