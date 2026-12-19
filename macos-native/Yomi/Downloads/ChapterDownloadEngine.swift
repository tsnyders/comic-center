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
            fetch: DownloadQueue.fetch(with: URLSession(configuration: configuration), clearance: OnlineSources.clearance),
            maxConcurrentChapters: YomiSettings.chaptersAtOnce,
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

    /// Verify in Browser for a chapter a site check failed: the URL that failed, else
    /// (after a relaunch) the source's site.
    static func siteCheckURL(chapterID: Int64, sourceID: String) async -> URL? {
        if let url = await queue?.siteCheckURL(chapterID) { return url }
        return OnlineSources.registry[sourceID]?.baseURL
    }

    /// What the title screen's download controls do to chapters.
    enum Action: String {
        case download, pause, resume, retry
        /// Cancel a download or delete a finished one: the row and every file.
        case delete
    }

    /// Settings' "Chapters downloading at once", applied to the running queue.
    static func setChaptersAtOnce(_ count: Int) {
        guard let queue else { return }
        Task { await queue.setMaxConcurrentChapters(count) }
    }

    /// When "Delete chapters after reading" is on: deletes this title's finished downloads of
    /// read chapters, except the one still open in the reader.
    static func deleteReadDownloads(mangaID: Int64, keeping chapterID: Int64?) {
        guard let queue, UserDefaults.standard.bool(forKey: YomiSettings.deleteAfterReadKey) else { return }
        Task {
            do {
                let count = try await queue.deleteReadDownloads(mangaID: mangaID, keeping: chapterID)
                if count > 0 { downloadsLog.info("Deleted \(count) read chapters of title \(mangaID)") }
            } catch {
                downloadsLog.error("Delete after reading failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Stops the queue and deletes every downloaded file and row.
    static func deleteAll() async throws {
        guard let queue else { return }
        try await queue.deleteAll()
        downloadsLog.info("Deleted all downloads")
    }

    /// Puts these chapters in this order, in the places in line they already hold.
    static func reorder(_ chapterIDs: [Int64]) {
        guard let queue, chapterIDs.count > 1 else { return }
        Task {
            do {
                try await queue.reorder(chapterIDs)
            } catch {
                downloadsLog.error("Reorder failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    static func perform(_ action: Action, _ chapterIDs: [Int64]) {
        guard let queue, !chapterIDs.isEmpty else { return }
        Task {
            do {
                switch action {
                case .download:
                    let count = try await queue.enqueue(chapterIDs)
                    downloadsLog.info("Queued \(count) of \(chapterIDs.count) chapters")
                case .pause: try await queue.pause(chapterIDs)
                case .resume: try await queue.resume(chapterIDs)
                case .retry: try await queue.retry(chapterIDs)
                case .delete: try await queue.delete(chapterIDs)
                }
            } catch {
                downloadsLog.error(
                    "\(action.rawValue, privacy: .public) of \(chapterIDs.count) chapters failed: \(String(describing: error), privacy: .public)")
            }
        }
    }
}
