import Foundation
import GRDB
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum ChapterDownloadError: Error, Equatable, LocalizedError {
    case unknownSource(String)
    /// The site answered a page with something that is not an image.
    case notAnImage(page: Int)
    /// A page was missing from disk when the chapter should have been complete.
    case missingPage(Int)

    public var errorDescription: String? {
        switch self {
        case .unknownSource(let id): "The Mac app doesn’t have the source \(id)."
        case .notAnImage(let page): "Page \(page) isn’t an image (the site may want a check in the reader)."
        case .missingPage(let page): "Page \(page) is missing from disk."
        }
    }
}

/// Downloads queued chapters to disk, in line order: one chapter at a time by default,
/// a few pages of it in parallel. Page lists come from the source as in the reader (so the
/// in-app browser and Cloudflare clearance work the same way) and page requests carry the
/// source's image headers (`PageDownloader.request`). The queue lives in the
/// `chapter_download` table, so it survives a restart; observe it with
/// `AppDatabase.chapterDownloads()`.
public actor DownloadQueue {
    /// Downloads a page: its bytes and Content-Type. A non-2xx answer throws.
    public typealias Fetch = @Sendable (URLRequest) async throws -> (data: Data, contentType: String?)
    /// After each change the queue makes: the row now, or nil when it was deleted.
    public typealias StateChange = @Sendable (_ chapterID: Int64, _ download: ChapterDownloadRecord?) -> Void

    let database: AppDatabase
    public nonisolated let files: ChapterDownloadFiles
    let sources: SourceRegistry
    let fetch: Fetch
    let pagesPerChapter: Int
    /// Shortest time between two page-count writes of a running chapter.
    let progressInterval: TimeInterval
    public private(set) var maxConcurrentChapters: Int
    private let onChange: StateChange
    private var running: [Int64: Task<Void, Never>] = [:]
    private var siteChecks: [Int64: URL] = [:]
    private var started = false

    public init(
        database: AppDatabase, files: ChapterDownloadFiles, sources: SourceRegistry, fetch: @escaping Fetch,
        maxConcurrentChapters: Int = 1, pagesPerChapter: Int = 3, progressInterval: TimeInterval = 0.25,
        onChange: @escaping StateChange = { _, _ in }
    ) {
        self.database = database
        self.files = files
        self.sources = sources
        self.fetch = fetch
        self.maxConcurrentChapters = max(maxConcurrentChapters, 1)
        self.pagesPerChapter = max(pagesPerChapter, 1)
        self.progressInterval = progressInterval
        self.onChange = onChange
    }

    /// Downloads with `session`, with `clearance`'s cookie for hosts that have one; a
    /// Cloudflare check throws `SiteCheckRequired`, another non-2xx answer `HTTPStatusError`.
    public static func fetch(with session: URLSession, clearance: CloudflareClearance? = nil) -> Fetch {
        let transport = HTTPClient.transport(session)
        return { request in
            let (data, response) = try await HTTPClient.image(request, clearance: clearance, transport: transport)
            return (data, response.value(forHTTPHeaderField: "Content-Type"))
        }
    }

    /// The URL whose site check failed this chapter's last download, for Verify in Browser.
    /// Kept in memory only: after a relaunch the app falls back to the source's site.
    public func siteCheckURL(_ chapterID: Int64) -> URL? {
        siteChecks[chapterID]
    }

    /// Puts chapters a quit interrupted back in line, then starts downloading.
    public func start() async throws {
        let interrupted = try await database.writer.write { db in
            let rows = try ChapterDownloadRecord.filter(Column("state") == ChapterDownloadRecord.State.downloading.rawValue)
                .fetchAll(db)
            return try rows.map { row in
                var row = row
                row.state = .queued
                try row.update(db)
                return row
            }
        }
        for row in interrupted { onChange(row.chapterID, row) }
        started = true
        pump()
    }

    /// Settings' "Chapters downloading at once". Raising it starts more chapters now; lowering
    /// it lets running ones finish and starts no new ones until there is room.
    public func setMaxConcurrentChapters(_ count: Int) {
        maxConcurrentChapters = max(count, 1)
        pump()
    }

    // MARK: Commands

    /// Adds chapters to the end of the line. Paused and failed ones go back in line in their old
    /// place; queued, running and finished ones are left alone. Returns how many were queued.
    @discardableResult
    public func enqueue(_ chapterIDs: [Int64], at date: Date = Date()) async throws -> Int {
        try await requeue(chapterIDs, from: [.paused, .failed], addingNew: date)
    }

    public func resume(_ chapterIDs: [Int64]) async throws {
        try await requeue(chapterIDs, from: [.paused], addingNew: nil)
    }

    public func retry(_ chapterIDs: [Int64]) async throws {
        try await requeue(chapterIDs, from: [.failed], addingNew: nil)
    }

    /// Stops chapters without losing the pages already on disk; `resume` continues them.
    public func pause(_ chapterIDs: [Int64]) async throws {
        let paused = try await database.writer.write { db in
            try ChapterDownloadRecord.fetchAll(db, keys: chapterIDs)
                .filter { $0.state == .queued || $0.state == .downloading }
                .map { row in
                    var row = row
                    row.state = .paused
                    try row.update(db)
                    return row
                }
        }
        for row in paused {
            running[row.chapterID]?.cancel()
            onChange(row.chapterID, row)
        }
    }

    /// Cancels queued or running downloads and deletes finished ones: the rows and every file.
    public func delete(_ chapterIDs: [Int64]) async throws {
        let folders = try await database.writer.write { db in
            var folders: [Int64: URL] = [:]
            for id in chapterIDs {
                guard try ChapterDownloadRecord.deleteOne(db, key: id) else { continue }
                if let chapter = try ChapterRecord.fetchOne(db, key: id),
                   let manga = try MangaRecord.fetchOne(db, key: chapter.mangaID) {
                    folders[id] = files.directory(manga: manga, chapter: chapter)
                }
            }
            return folders
        }
        // Wait for running downloads to stop, so no page lands after the folder is gone.
        let stopping = chapterIDs.compactMap { running[$0] }
        for task in stopping { task.cancel() }
        for task in stopping { await task.value }
        for (id, folder) in folders {
            try? FileManager.default.removeItem(at: folder)
            onChange(id, nil)
        }
    }

    /// Settings' "Delete chapters after reading": deletes the title's finished downloads of
    /// read chapters, except `keeping` (the chapter open in the reader, so its pages stay until
    /// the reader moves on or closes). Returns how many were deleted.
    @discardableResult
    public func deleteReadDownloads(mangaID: Int64, keeping: Int64? = nil) async throws -> Int {
        let ids = try await database.writer.read { db in
            try Int64.fetchAll(db, sql: """
                SELECT d.chapterID FROM chapter_download d JOIN chapter c ON c.id = d.chapterID
                WHERE c.mangaID = ? AND c.isRead AND d.state = 'done' AND d.chapterID IS NOT ?
                """, arguments: [mangaID, keeping])
        }
        try await delete(ids)
        return ids.count
    }

    /// Settings' "Delete All Downloads": stops every download, deletes every row and
    /// everything under the downloads folder (the folder itself stays).
    public func deleteAll() async throws {
        let ids = try await database.writer.write { db in
            let ids = try Int64.fetchAll(db, sql: "SELECT chapterID FROM chapter_download")
            try ChapterDownloadRecord.deleteAll(db)
            return ids
        }
        let stopping = Array(running.values)
        for task in stopping { task.cancel() }
        for task in stopping { await task.value }
        let manager = FileManager.default
        for item in (try? manager.contentsOfDirectory(at: files.root, includingPropertiesForKeys: nil)) ?? [] {
            try? manager.removeItem(at: item)
        }
        for id in ids { onChange(id, nil) }
    }

    /// Puts these downloads in this order, in the places in line they already hold, so the
    /// rest of the line keeps its order: reordering one title's chapters leaves other titles'
    /// chapters where they were. Unknown ids are ignored.
    public func reorder(_ chapterIDs: [Int64]) async throws {
        try await database.writer.write { db in
            var seen = Set<Int64>()
            let ids = chapterIDs.filter { seen.insert($0).inserted }
            let rows = try ChapterDownloadRecord.fetchAll(db, keys: ids)
            let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.chapterID, $0) })
            let ordered = ids.compactMap { byID[$0] }
            let positions = rows.map(\.position).sorted()
            for (row, position) in zip(ordered, positions) where row.position != position {
                try db.execute(
                    sql: "UPDATE chapter_download SET position = ? WHERE chapterID = ?", arguments: [position, row.chapterID])
            }
        }
        pump()
    }

    @discardableResult
    private func requeue(_ chapterIDs: [Int64], from states: Set<ChapterDownloadRecord.State>, addingNew date: Date?) async throws -> Int {
        let queued = try await database.writer.write { db in
            var position = try Int64.fetchOne(db, sql: "SELECT MAX(position) FROM chapter_download") ?? 0
            var queued: [ChapterDownloadRecord] = []
            var seen = Set<Int64>()
            for id in chapterIDs where seen.insert(id).inserted {
                if var row = try ChapterDownloadRecord.fetchOne(db, key: id) {
                    guard states.contains(row.state) else { continue }
                    row.state = .queued
                    row.error = nil
                    try row.update(db)
                    queued.append(row)
                } else if let date, try ChapterRecord.exists(db, key: id) {
                    position += 1
                    let row = ChapterDownloadRecord(chapterID: id, queuedAt: date, position: position)
                    try row.insert(db)
                    queued.append(row)
                }
            }
            return queued
        }
        for row in queued { onChange(row.chapterID, row) }
        pump()
        return queued.count
    }

    // MARK: Running

    /// Starts the next queued chapters while there is room.
    private func pump() {
        guard started, running.count < maxConcurrentChapters else { return }
        let busy = Array(running.keys)
        let next: [Int64]
        do {
            next = try database.writer.read { db in
                try Int64.fetchAll(
                    db,
                    sql: """
                        SELECT chapterID FROM chapter_download WHERE state = 'queued' AND chapterID NOT IN (\(databaseQuestionMarks(count: busy.count)))
                        ORDER BY position LIMIT ?
                        """,
                    arguments: StatementArguments(busy + [Int64(maxConcurrentChapters - running.count)]))
            }
        } catch {
            return
        }
        for id in next {
            running[id] = Task {
                await self.run(id)
                self.running[id] = nil
                self.pump()
            }
        }
    }

    private func run(_ id: Int64) async {
        let job: (ChapterRecord, MangaRecord)?
        do {
            job = try await database.writer.write { db -> (ChapterRecord, MangaRecord)? in
                guard var row = try ChapterDownloadRecord.fetchOne(db, key: id), row.state == .queued,
                      let chapter = try ChapterRecord.fetchOne(db, key: id),
                      let manga = try MangaRecord.fetchOne(db, key: chapter.mangaID)
                else { return nil }
                row.state = .downloading
                row.error = nil
                try row.update(db)
                return (chapter, manga)
            }
        } catch {
            return
        }
        guard let (chapter, manga) = job else { return }
        notify(id)
        do {
            try await download(id, chapter: chapter, manga: manga)
        } catch {
            // Cancelled: pause or delete already set the row.
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            siteChecks[id] = (error as? SiteCheckRequired)?.url
            try? await update(id) { $0.state = .failed; $0.error = message }
        }
    }

    private func download(_ id: Int64, chapter: ChapterRecord, manga: MangaRecord) async throws {
        guard let source = sources[manga.sourceID] else { throw ChapterDownloadError.unknownSource(manga.sourceID) }
        let urls = try await source.pageURLs(chapterID: chapter.sourceChapterID)
        guard !urls.isEmpty else { throw SourceError.noPages("The source lists no pages for this chapter.") }
        try Task.checkCancellation()

        let folder = files.directory(manga: manga, chapter: chapter)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The manifest means complete; it comes back only once every page is on disk again.
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(ChapterDownloadFiles.manifestName))
        // Pages from before a pause or a quit are kept.
        let stored = files.storedPages(in: folder).filter { $0.key < urls.count }
        var done = stored.count
        var bytes = stored.values.reduce(0) { $0 + $1.bytes }
        try await update(id) { [done, bytes] in $0.pagesTotal = urls.count; $0.pagesDone = done; $0.bytes = bytes }

        let missing = urls.indices.filter { stored[$0] == nil }
        let fetch = fetch
        var throttle = ProgressThrottle(interval: progressInterval)
        _ = throttle.shouldPublish(at: Date())
        try await withThrowingTaskGroup(of: Int64.self) { group in
            var pending = missing.makeIterator()
            func add(_ index: Int) {
                group.addTask {
                    try await Self.downloadPage(index, url: urls[index], source: source, to: folder, fetch: fetch)
                }
            }
            for _ in 0..<pagesPerChapter {
                if let index = pending.next() { add(index) }
            }
            while let size = try await group.next() {
                done += 1
                bytes += size
                // Each page finished, at most about four writes a second.
                if throttle.shouldPublish(at: Date(), isFinal: done == urls.count) {
                    try await update(id) { [done, bytes] in $0.pagesDone = done; $0.bytes = bytes }
                }
                if let index = pending.next() { add(index) }
            }
        }
        try Task.checkCancellation()

        // Done only with every page on disk; the manifest is written last.
        let pages = files.storedPages(in: folder)
        let names = try urls.indices.map { index in
            guard let page = pages[index] else { throw ChapterDownloadError.missingPage(index + 1) }
            return page.name
        }
        let total = names.indices.reduce(Int64(0)) { $0 + (pages[$1]?.bytes ?? 0) }
        try files.writeManifest(
            .init(
                sourceID: manga.sourceID, mangaID: manga.sourceMangaID, chapterID: chapter.sourceChapterID,
                title: manga.title, chapter: chapter.title, pages: names, bytes: total, completedAt: Date()),
            in: folder)
        try Task.checkCancellation()
        try await update(id) {
            $0.state = .done
            $0.pagesDone = names.count
            $0.bytes = total
            $0.error = nil
        }
    }

    /// Downloads page `index` and writes it atomically as 0001.<ext>; returns its size.
    private static func downloadPage(
        _ index: Int, url: URL, source: any MangaSource, to folder: URL, fetch: Fetch
    ) async throws -> Int64 {
        let (data, contentType) = try await fetch(PageDownloader.request(for: url, source: source))
        guard !data.isEmpty else { throw URLError(.zeroByteResource) }
        guard let ext = ChapterDownloadFiles.pageExtension(data: data, contentType: contentType) else {
            throw ChapterDownloadError.notAnImage(page: index + 1)
        }
        try Task.checkCancellation()
        try data.write(to: folder.appendingPathComponent(ChapterDownloadFiles.pageName(index, ext: ext)), options: .atomic)
        return Int64(data.count)
    }

    /// Changes a running download's row; does nothing once it was paused or deleted.
    private func update(_ id: Int64, _ change: @Sendable @escaping (inout ChapterDownloadRecord) -> Void) async throws {
        let row = try await database.writer.write { db -> ChapterDownloadRecord? in
            guard var row = try ChapterDownloadRecord.fetchOne(db, key: id), row.state == .downloading else { return nil }
            let before = row.state
            change(&row)
            try row.update(db)
            return row.state == before ? nil : row
        }
        if let row { onChange(id, row) }
    }

    private func notify(_ id: Int64) {
        onChange(id, try? database.chapterDownload(chapterID: id))
    }
}
