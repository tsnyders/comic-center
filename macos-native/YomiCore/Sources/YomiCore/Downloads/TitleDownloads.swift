import Foundation
import GRDB

/// Limits how often a running download writes its page count, so the screen gets at most
/// about four updates a second however fast pages arrive. The last page always goes out.
public struct ProgressThrottle: Sendable {
    public let interval: TimeInterval
    private var last: Date?

    public init(interval: TimeInterval = 0.25) {
        self.interval = interval
    }

    /// True for the first update, the final one, and any `interval` after the last one sent.
    public mutating func shouldPublish(at now: Date, isFinal: Bool = false) -> Bool {
        if !isFinal, let last, now.timeIntervalSince(last) < interval { return false }
        last = now
        return true
    }
}

/// The title header's "Downloading 2 of 5 · 37%". The batch is every queued or running
/// chapter of the title plus those finished since the oldest of them was queued (line order).
public struct TitleDownloadSummary: Sendable, Hashable {
    /// Chapters in the batch.
    public var total: Int
    /// Chapters of the batch already done.
    public var finished: Int
    /// A chapter of the batch is downloading now (else all are waiting their turn).
    public var isDownloading: Bool
    /// 0…1 over the whole batch: finished chapters count whole, running ones by page.
    public var fraction: Double

    /// The chapter being worked on, 1-based: "2" in "2 of 5".
    public var current: Int { min(finished + 1, total) }

    /// Nil when nothing of the title is queued or downloading.
    public init?(downloads: [ChapterDownloadRecord]) {
        let active = downloads.filter { $0.state == .queued || $0.state == .downloading }
        guard let start = active.map(\.position).min() else { return nil }
        let batch = downloads.filter {
            $0.position >= start && ($0.state == .queued || $0.state == .downloading || $0.state == .done)
        }
        total = batch.count
        finished = batch.count(where: { $0.state == .done })
        isDownloading = batch.contains { $0.state == .downloading }
        let running = batch.filter { $0.state == .downloading }.reduce(0) { $0 + $1.progress }
        fraction = min((Double(finished) + running) / Double(total), 1)
    }
}

extension TitleDetailPage {
    /// What the Download menu queues, in reading order: unread chapters the source still lists
    /// and that are not downloaded, queued or downloading (paused and failed ones go back in line).
    /// `limit` nil means all of them; `unreadOnly` false means every chapter.
    public func chaptersToDownload(
        limit: Int?, unreadOnly: Bool = true, downloads: [Int64: ChapterDownloadRecord]
    ) -> [ChapterRecord] {
        let candidates = chapters.filter { chapter in
            guard let id = chapter.id, !chapter.isRemoved, !(unreadOnly && chapter.isRead) else { return false }
            switch downloads[id]?.state {
            case nil, .paused, .failed: return true
            case .queued, .downloading, .done: return false
            }
        }
        return limit.map { Array(candidates.prefix(max($0, 0))) } ?? candidates
    }
}

extension AppDatabase {
    /// One title's downloads in line order, again after each change to them (page progress
    /// included). Changes to other titles' downloads do not emit.
    public func chapterDownloads(mangaID: Int64) -> AsyncValueObservation<[ChapterDownloadRecord]> {
        ValueObservation
            .tracking { db in
                try ChapterDownloadRecord.fetchAll(
                    db,
                    sql: """
                        SELECT chapter_download.* FROM chapter_download
                        JOIN chapter ON chapter.id = chapter_download.chapterID
                        WHERE chapter.mangaID = ? ORDER BY chapter_download.position
                        """,
                    arguments: [mangaID])
            }
            .removeDuplicates()
            .values(in: writer)
    }
}
