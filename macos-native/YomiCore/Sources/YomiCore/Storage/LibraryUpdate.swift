import Foundation
import GRDB

/// A library title whose refresh failed.
public struct LibraryUpdateFailure: Sendable, Hashable, Identifiable {
    public var mangaID: Int64
    public var title: String
    public var message: String

    public var id: Int64 { mangaID }

    public init(mangaID: Int64, title: String, message: String) {
        self.mangaID = mangaID
        self.title = title
        self.message = message
    }
}

/// How far an Update Library run is.
public struct LibraryUpdateProgress: Sendable, Hashable {
    /// Library titles whose source the Mac has: the ones refreshed.
    public var total = 0
    /// Titles refreshed so far, failed ones included.
    public var done = 0
    /// Chapters the refreshes added.
    public var newChapters = 0
    /// Library titles left out because their source is not on the Mac.
    public var skipped = 0
    public var failures: [LibraryUpdateFailure] = []

    public init() {}

    public var fraction: Double { total > 0 ? Double(done) / Double(total) : 1 }
}

/// When the automatic check on launch runs.
public enum LibraryUpdateSchedule {
    /// True when there has been no run yet, the last one is at least `hours` old,
    /// or it is in the future (the clock was changed).
    public static func isDue(lastRun: Date?, everyHours hours: Int, now: Date = Date()) -> Bool {
        guard let lastRun else { return true }
        let elapsed = now.timeIntervalSince(lastRun)
        return elapsed < 0 || elapsed >= Double(max(hours, 0)) * 3600
    }
}

extension AppDatabase {
    /// Refreshes every library title from its source (`refreshTitle`), `concurrency` at a time,
    /// A to Z. Titles from sources not in `sources` are skipped; a failure is recorded and the run
    /// goes on. The stream yields the progress at the start and after each title, and finishes
    /// when every title is done; ending the iteration (or cancelling its task) stops the run.
    /// With `downloadNew` (Settings: "Download new chapters automatically") each title's new
    /// chapters go in line as soon as that title is refreshed; the queue skips chapters already
    /// downloaded, queued or running, and puts paused or failed ones back in line.
    public func updateLibrary(
        sources: SourceRegistry, concurrency: Int = 3, at date: Date = Date(), downloadNew: DownloadQueue? = nil
    ) -> AsyncStream<LibraryUpdateProgress> {
        AsyncStream { continuation in
            let task = Task {
                await self.runLibraryUpdate(sources: sources, concurrency: concurrency, at: date, downloadNew: downloadNew) {
                    continuation.yield($0)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct UpdateTarget: Sendable, FetchableRecord, Decodable {
        var id: Int64
        var title: String
        var sourceID: String
    }

    private func runLibraryUpdate(
        sources: SourceRegistry, concurrency: Int, at date: Date, downloadNew: DownloadQueue?,
        report: @Sendable (LibraryUpdateProgress) -> Void
    ) async {
        var progress = LibraryUpdateProgress()
        let targets: [UpdateTarget]
        do {
            targets = try await writer.read { db in
                try UpdateTarget.fetchAll(
                    db, sql: "SELECT id, title, sourceID FROM manga WHERE inLibrary = 1 ORDER BY title COLLATE NOCASE, id")
            }
        } catch {
            progress.failures = [LibraryUpdateFailure(mangaID: 0, title: "Library", message: Self.message(for: error))]
            report(progress)
            return
        }
        let runnable = targets.filter { sources[$0.sourceID] != nil }
        progress.total = runnable.count
        progress.skipped = targets.count - runnable.count
        report(progress)

        await withTaskGroup(of: (UpdateTarget, Result<TitleRefreshResult, any Error>).self) { group in
            var next = 0
            func startNext() {
                guard next < runnable.count, !Task.isCancelled else { return }
                let target = runnable[next]
                next += 1
                group.addTask {
                    do {
                        return (target, .success(try await self.refreshTitle(mangaID: target.id, sources: sources, at: date)))
                    } catch {
                        return (target, .failure(error))
                    }
                }
            }
            for _ in 0..<max(concurrency, 1) { startNext() }
            while let (target, result) = await group.next() {
                switch result {
                case .success(let refreshed):
                    progress.newChapters += refreshed.added
                    if let downloadNew, !refreshed.addedChapterIDs.isEmpty {
                        do {
                            try await downloadNew.enqueue(refreshed.addedChapterIDs, at: date)
                        } catch {
                            progress.failures.append(LibraryUpdateFailure(
                                mangaID: target.id, title: target.title,
                                message: "Couldn’t queue its new chapters: \(Self.message(for: error))"))
                        }
                    }
                case .failure(let error) where error is CancellationError || Task.isCancelled:
                    break
                case .failure(let error):
                    progress.failures.append(
                        LibraryUpdateFailure(mangaID: target.id, title: target.title, message: Self.message(for: error)))
                }
                progress.done += 1
                report(progress)
                startNext()
            }
        }
    }

    static func message(for error: any Error) -> String {
        if let error = error as? LocalizedError, let description = error.errorDescription { return description }
        return String(describing: error)
    }
}
