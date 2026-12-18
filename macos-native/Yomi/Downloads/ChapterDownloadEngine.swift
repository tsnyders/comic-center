import Foundation
import os
import YomiCore

private let downloadsLog = Logger(subsystem: "com.comiccenter.yomi.mac", category: "downloads")

/// The app's side of chapter downloads; the logic is YomiCore's `DownloadQueue`. Pages go to
/// Application Support/Yomi/Downloads. Page lists come from `OnlineSources`, so the in-app
/// browser and Cloudflare checks work as they do in the reader.
@MainActor
enum ChapterDownloadEngine {
    static let files = ChapterDownloadFiles(
        root: URL.applicationSupportDirectory.appending(path: "Yomi/Downloads", directoryHint: .isDirectory))
    private(set) static var queue: DownloadQueue?

    /// Starts the queue on the library database; downloads a quit interrupted start again.
    /// Call after `OnlineSources.database` is set.
    static func start(database: AppDatabase) {
        guard queue == nil else { return }
        // Pages go to disk, not into the reader's page cache.
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        let queue = DownloadQueue(
            database: database, files: files, sources: OnlineSources.registry,
            fetch: DownloadQueue.fetch(with: URLSession(configuration: configuration)),
            onChange: { chapterID, download in
                guard let download else {
                    downloadsLog.info("Chapter \(chapterID): deleted")
                    return
                }
                downloadsLog.info(
                    "Chapter \(chapterID): \(download.state.rawValue, privacy: .public), \(download.pagesDone)/\(download.pagesTotal) pages, \(download.bytes) bytes \(download.error ?? "", privacy: .public)")
            })
        self.queue = queue
        Task {
            do {
                try await queue.start()
            } catch {
                downloadsLog.error("Download queue failed to start: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// TEMPORARY (downloads step 1): the chapter list's Download Chapter item. Step 2's title
    /// screen controls replace it.
    static func enqueue(_ chapterIDs: [Int64]) {
        guard let queue else { return }
        Task {
            do {
                let count = try await queue.enqueue(chapterIDs)
                downloadsLog.info("Queued \(count) of \(chapterIDs.count) chapters")
            } catch {
                downloadsLog.error("Queueing chapters failed: \(String(describing: error), privacy: .public)")
            }
        }
    }
}
