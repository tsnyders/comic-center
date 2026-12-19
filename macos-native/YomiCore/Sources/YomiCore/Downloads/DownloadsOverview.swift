import Foundation
import GRDB

/// One row of the Downloads queue: the download with its chapter and title.
public struct DownloadQueueItem: Sendable, Hashable, Identifiable, FetchableRecord {
    public var download: ChapterDownloadRecord
    public var mangaID: Int64
    public var mangaTitle: String
    public var sourceID: String
    public var coverURL: URL?
    public var chapterTitle: String
    public var chapterNumber: Double?

    public var id: Int64 { download.chapterID }

    public init(row: Row) throws {
        download = try ChapterDownloadRecord(row: row)
        mangaID = row["mangaID"]
        mangaTitle = row["mangaTitle"]
        sourceID = row["sourceID"]
        coverURL = row["coverURL"]
        chapterTitle = row["chapterTitle"]
        chapterNumber = row["chapterNumber"]
    }
}

/// A title with finished downloads: how many chapters and how much space they take.
public struct DownloadedTitle: Decodable, Sendable, Hashable, Identifiable, FetchableRecord {
    public var id: Int64
    public var title: String
    public var sourceID: String
    public var coverURL: URL?
    public var chapterCount: Int
    public var bytes: Int64
}

/// Everything the Downloads screen draws, read in one transaction.
public struct DownloadsOverview: Sendable, Hashable {
    /// Every download in line order, except finished ones Clear Finished hid.
    public var queue: [DownloadQueueItem]
    /// Titles with at least one finished chapter, A to Z.
    public var titles: [DownloadedTitle]
    /// Bytes on disk for every download, partly downloaded chapters included.
    public var totalBytes: Int64

    public init(queue: [DownloadQueueItem] = [], titles: [DownloadedTitle] = [], totalBytes: Int64 = 0) {
        self.queue = queue
        self.titles = titles
        self.totalBytes = totalBytes
    }

    /// Chapters queued or downloading now: the sidebar badge.
    public var activeCount: Int {
        queue.count { $0.download.state == .queued || $0.download.state == .downloading }
    }
}

extension AppDatabase {
    /// The Downloads screen, then again after each change to a download (page progress included).
    public func downloadsOverview() -> AsyncValueObservation<DownloadsOverview> {
        ValueObservation
            .tracking { try Self.downloadsOverview($0) }
            .removeDuplicates()
            .values(in: writer)
    }

    static func downloadsOverview(_ db: Database) throws -> DownloadsOverview {
        let queue = try DownloadQueueItem.fetchAll(db, sql: """
            SELECT d.*, c.mangaID, c.title AS chapterTitle, c.number AS chapterNumber,
                   m.title AS mangaTitle, m.sourceID, m.coverURL
            FROM chapter_download d
            JOIN chapter c ON c.id = d.chapterID
            JOIN manga m ON m.id = c.mangaID
            WHERE NOT (d.state = 'done' AND d.isCleared)
            ORDER BY d.position, d.chapterID
            """)
        let titles = try DownloadedTitle.fetchAll(db, sql: """
            SELECT m.id, m.title, m.sourceID, m.coverURL, COUNT(*) AS chapterCount, SUM(d.bytes) AS bytes
            FROM chapter_download d
            JOIN chapter c ON c.id = d.chapterID
            JOIN manga m ON m.id = c.mangaID
            WHERE d.state = 'done'
            GROUP BY m.id
            ORDER BY m.title COLLATE NOCASE, m.id
            """)
        let total = try Int64.fetchOne(db, sql: "SELECT COALESCE(SUM(bytes), 0) FROM chapter_download") ?? 0
        return DownloadsOverview(queue: queue, titles: titles, totalBytes: total)
    }

    /// How many chapters are queued or downloading; emits only when the count changes.
    public func activeDownloadCount() -> AsyncValueObservation<Int> {
        ValueObservation
            .tracking { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM chapter_download WHERE state IN ('queued', 'downloading')") ?? 0
            }
            .removeDuplicates()
            .values(in: writer)
    }

    /// Titles with at least one finished download, for the Library's cover badges: one
    /// query for the whole library. Emits only when the set changes.
    public func downloadedMangaIDs() -> AsyncValueObservation<Set<Int64>> {
        ValueObservation
            .tracking { db in
                Set(try Int64.fetchAll(db, sql: """
                    SELECT DISTINCT c.mangaID FROM chapter_download d JOIN chapter c ON c.id = d.chapterID
                    WHERE d.state = 'done'
                    """))
            }
            .removeDuplicates()
            .values(in: writer)
    }

    /// A title's finished chapters, for Delete on the Downloaded list.
    public func downloadedChapterIDs(mangaID: Int64) throws -> [Int64] {
        try writer.read { db in
            try Int64.fetchAll(db, sql: """
                SELECT d.chapterID FROM chapter_download d JOIN chapter c ON c.id = d.chapterID
                WHERE c.mangaID = ? AND d.state = 'done' ORDER BY d.position
                """, arguments: [mangaID])
        }
    }

    /// Clear Finished: hides done downloads from the queue. The files and the rows stay, so
    /// the chapters still read offline and still count on the Downloaded list.
    public func clearFinishedDownloads() async throws {
        try await writer.write { db in
            try db.execute(sql: "UPDATE chapter_download SET isCleared = 1 WHERE state = 'done' AND NOT isCleared")
        }
    }
}
