import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import GRDB
import Synchronization
import Testing
@testable import YomiCore

// MARK: Fakes

private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4])

/// Lists `pageCount` pages per chapter at https://img.example/<chapter>/<n>, and counts the calls.
private final class PageSource: MangaSource, @unchecked Sendable {
    let id = "pages_en"
    let name = "Pages"
    let baseURL = URL(string: "https://pages.example")!
    let language = "en"
    var imageHeaders: [String: String] { ["Referer": "https://pages.example/"] }
    let pageCount: Int
    let listCalls = Mutex<[String]>([])
    /// What `chapters` answers, for Update Library.
    let listed = Mutex<[ChapterInfo]>([])

    init(pageCount: Int = 5) { self.pageCount = pageCount }

    func popular(page: Int) async throws -> Page<MangaSummary> { throw SourceError.unsupported("popular") }
    func latest(page: Int) async throws -> Page<MangaSummary> { throw SourceError.unsupported("latest") }
    func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        throw SourceError.unsupported("search")
    }
    func detail(mangaID: String) async throws -> MangaDetail { MangaDetail(id: mangaID, title: "") }
    func chapters(mangaID: String) async throws -> [ChapterInfo] { listed.withLock { $0 } }
    func pageURLs(chapterID: String) async throws -> [URL] {
        listCalls.withLock { $0.append(chapterID) }
        let folder = chapterID.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        return (1...pageCount).map { URL(string: "https://img.example/\(folder)/\($0)")! }
    }
}

/// Serves PNG bytes, logs every request, and can hold, fail or garble chosen pages.
private final class PageServer: Sendable {
    struct State {
        var requests: [URLRequest] = []
        var held: Set<String> = []
        var failures: [String: Int] = [:]
        var garbled: Set<String> = []
        var checks: Set<String> = []
    }
    let state = Mutex(State())

    var requests: [URLRequest] { state.withLock { $0.requests } }
    func hold(_ path: String) { state.withLock { _ = $0.held.insert(path) } }
    func release(_ path: String) { state.withLock { _ = $0.held.remove(path) } }
    /// The next `times` requests for `path` answer HTTP 500.
    func fail(_ path: String, times: Int = 1) { state.withLock { $0.failures[path] = times } }
    func garble(_ path: String) { state.withLock { _ = $0.garbled.insert(path) } }
    /// Requests for `path` hit a Cloudflare check.
    func check(_ path: String) { state.withLock { _ = $0.checks.insert(path) } }
    func count(_ path: String) -> Int { requests.count { $0.url?.path == path } }

    var fetch: DownloadQueue.Fetch {
        { request in
            let path = request.url!.path
            self.state.withLock { $0.requests.append(request) }
            while self.state.withLock({ $0.held.contains(path) }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            let failing = self.state.withLock { state -> Bool in
                guard let left = state.failures[path], left > 0 else { return false }
                state.failures[path] = left - 1
                return true
            }
            if failing { throw HTTPStatusError(status: 500, url: request.url) }
            if self.state.withLock({ $0.checks.contains(path) }) { throw SiteCheckRequired(url: request.url, underlying: nil) }
            if self.state.withLock({ $0.garbled.contains(path) }) {
                return (Data("<html>Just a moment...</html>".utf8), "text/html")
            }
            return (png, "image/png")
        }
    }
}

private final class Harness: Sendable {
    let db: AppDatabase
    let files: ChapterDownloadFiles
    let source: PageSource
    let server = PageServer()
    let manga: MangaRecord
    let chapters: [ChapterRecord]
    let changes = Mutex<[(Int64, ChapterDownloadRecord.State?)]>([])

    init(pageCount: Int = 5, chapterIDs: [String] = ["c1", "c2", "c3"]) throws {
        db = try AppDatabase.inMemory()
        files = ChapterDownloadFiles(
            root: FileManager.default.temporaryDirectory.appendingPathComponent("yomi-dl-\(UUID().uuidString)"))
        source = PageSource(pageCount: pageCount)
        let (manga, chapters) = try db.writer.write { db in
            var manga = MangaRecord(sourceID: "pages_en", sourceMangaID: "title-1", title: "Title")
            try manga.insert(db)
            let chapters = try zip(chapterIDs.indices, chapterIDs).map { index, id in
                var chapter = ChapterRecord(mangaID: manga.id!, sourceChapterID: id, title: id, number: Double(index + 1))
                try chapter.insert(db)
                return chapter
            }
            return (manga, chapters)
        }
        self.manga = manga
        self.chapters = chapters
    }

    deinit { try? FileManager.default.removeItem(at: files.root) }

    func queue(maxConcurrentChapters: Int = 1, progressInterval: TimeInterval = 0) -> DownloadQueue {
        DownloadQueue(
            database: db, files: files, sources: SourceRegistry([source]), fetch: server.fetch,
            maxConcurrentChapters: maxConcurrentChapters, pagesPerChapter: 3, progressInterval: progressInterval,
            onChange: { [self] id, row in self.changes.withLock { $0.append((id, row?.state)) } })
    }

    func id(_ index: Int) -> Int64 { chapters[index].id! }
    func row(_ index: Int) throws -> ChapterDownloadRecord? { try db.chapterDownload(chapterID: id(index)) }
    func folder(_ index: Int) -> URL { files.directory(manga: manga, chapter: chapters[index]) }

    /// Polls until `condition` holds (5 s at most).
    func wait(_ what: String, _ condition: () throws -> Bool) async throws {
        for _ in 0..<1000 {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Timed out waiting for \(what)")
    }

    func waitFor(_ index: Int, _ state: ChapterDownloadRecord.State) async throws {
        try await wait("chapter \(index) \(state)") { try row(index)?.state == state }
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
}

// MARK: Schema

@Test func migrationV5AddsTheDownloadTableToAV4Database() throws {
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v4")
    #expect(try queue.read { try $0.tableExists("chapter_download") } == false)
    let db = try AppDatabase(queue)
    #expect(try queue.read { try AppDatabase.migrator.appliedIdentifiers($0) }.isSuperset(of: ["v5", "v6"]))

    let chapterID = try db.writer.write { db in
        var manga = MangaRecord(sourceID: "s", sourceMangaID: "m", title: "T")
        try manga.insert(db)
        var chapter = ChapterRecord(mangaID: manga.id!, sourceChapterID: "c", title: "C")
        try chapter.insert(db)
        try ChapterDownloadRecord(
            chapterID: chapter.id!, state: .failed, pagesDone: 2, pagesTotal: 9, bytes: 1234, error: "HTTP 500",
            queuedAt: Date(timeIntervalSince1970: 1_000), position: 1
        ).insert(db)
        return chapter.id!
    }
    let row = try #require(try db.chapterDownload(chapterID: chapterID))
    #expect(row.state == .failed && row.pagesDone == 2 && row.pagesTotal == 9 && row.bytes == 1234)
    #expect(row.error == "HTTP 500" && row.queuedAt == Date(timeIntervalSince1970: 1_000))
    // A deleted chapter takes its row along.
    _ = try db.writer.write { try ChapterRecord.deleteOne($0, key: chapterID) }
    #expect(try db.chapterDownload(chapterID: chapterID) == nil)
}

// MARK: Queue

@Test func queueDownloadsChaptersOneAtATimeInLineOrder() async throws {
    let h = try Harness()
    let queue = h.queue()
    try await queue.start()
    // Queued while the first is running: the line is c3, c1, c2.
    h.server.hold("/c3/1")
    #expect(try await queue.enqueue([h.id(2), h.id(0), h.id(0)]) == 2)
    try await h.waitFor(2, .downloading)
    #expect(try await queue.enqueue([h.id(1)]) == 1)
    #expect(try h.row(0)?.state == .queued)
    h.server.release("/c3/1")
    for index in 0..<3 { try await h.waitFor(index, .done) }

    #expect(h.source.listCalls.withLock { $0 } == ["c3", "c1", "c2"])
    // One chapter at a time: each chapter's page requests are contiguous.
    let order = h.server.requests.map { $0.url!.pathComponents[1] }
    #expect(order.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } } == ["c3", "c1", "c2"])
    // The source's image headers go with every page request.
    #expect(h.server.requests.allSatisfy { $0.value(forHTTPHeaderField: "Referer") == "https://pages.example/" })

    let row = try #require(try h.row(0))
    #expect(row.pagesDone == 5 && row.pagesTotal == 5 && row.bytes == Int64(5 * png.count) && row.error == nil)
    #expect(h.exists(h.folder(0).appendingPathComponent("0001.png")))
    #expect(h.exists(h.folder(0).appendingPathComponent("0005.png")))
    #expect(h.files.spaceUsed() > Int64(15 * png.count))
}

@Test func pauseKeepsFinishedPagesAndResumeFetchesOnlyTheRest() async throws {
    let h = try Harness()
    let queue = h.queue()
    try await queue.start()
    h.server.hold("/c1/3")
    try await queue.enqueue([h.id(0), h.id(1)])
    try await h.wait("two pages") { try (h.row(0)?.pagesDone ?? 0) >= 2 }
    try await queue.pause([h.id(0)])
    #expect(try h.row(0)?.state == .paused)
    // The next chapter takes the free slot.
    try await h.waitFor(1, .done)
    #expect(try h.row(0)?.state == .paused)
    #expect(h.exists(h.folder(0).appendingPathComponent("0001.png")))
    #expect(h.files.localPages(manga: h.manga, chapter: h.chapters[0]) == nil)

    h.server.release("/c1/3")
    try await queue.resume([h.id(0)])
    try await h.waitFor(0, .done)
    #expect(h.server.count("/c1/1") == 1)
    #expect(h.server.count("/c1/3") == 2)
    #expect(try h.row(0)?.pagesDone == 5)
}

@Test func deleteCancelsADownloadAndRemovesItsFiles() async throws {
    let h = try Harness()
    let queue = h.queue()
    try await queue.start()
    h.server.hold("/c1/4")
    try await queue.enqueue([h.id(0)])
    try await h.wait("some pages") { try (h.row(0)?.pagesDone ?? 0) >= 3 }
    #expect(h.exists(h.folder(0)))
    try await queue.delete([h.id(0)])
    #expect(try h.row(0) == nil)
    #expect(!h.exists(h.folder(0)))

    // A finished chapter, several at once.
    h.server.release("/c1/4")
    try await queue.enqueue([h.id(1), h.id(2)])
    try await h.waitFor(2, .done)
    try await queue.delete([h.id(1), h.id(2)])
    #expect(try h.row(1) == nil && h.row(2) == nil)
    #expect(!h.exists(h.folder(1)) && !h.exists(h.folder(2)))
    #expect(h.changes.withLock { $0 }.contains { $0.0 == h.id(2) && $0.1 == nil })
}

@Test func failedDownloadKeepsItsErrorAndRetrySucceeds() async throws {
    let h = try Harness()
    let queue = h.queue()
    try await queue.start()
    h.server.fail("/c1/2")
    try await queue.enqueue([h.id(0)])
    try await h.waitFor(0, .failed)
    #expect(try h.row(0)?.error?.contains("500") == true)
    #expect(h.files.localPages(manga: h.manga, chapter: h.chapters[0]) == nil)
    // Resume does not touch failed downloads; retry does.
    try await queue.resume([h.id(0)])
    #expect(try h.row(0)?.state == .failed)
    try await queue.retry([h.id(0)])
    try await h.waitFor(0, .done)
    #expect(try h.row(0)?.error == nil)
}

@Test func siteCheckFailureKeepsTheURLForVerifyInBrowser() async throws {
    let h = try Harness()
    let queue = h.queue()
    try await queue.start()
    h.server.check("/c1/3")
    try await queue.enqueue([h.id(0)])
    try await h.waitFor(0, .failed)
    #expect(try h.row(0)?.error == SiteCheckRequired.message)
    #expect(await queue.siteCheckURL(h.id(0)) == URL(string: "https://img.example/c1/3"))
    #expect(await queue.siteCheckURL(h.id(1)) == nil)
}

@Test func restartPutsAnInterruptedDownloadBackInLine() async throws {
    let h = try Harness()
    // The app quit mid-download: the row says downloading and page 1 is on disk.
    try await h.db.writer.write { db in
        try ChapterDownloadRecord(chapterID: h.id(0), state: .downloading, pagesDone: 1, pagesTotal: 5, queuedAt: Date(), position: 1)
            .insert(db)
    }
    try FileManager.default.createDirectory(at: h.folder(0), withIntermediateDirectories: true)
    try png.write(to: h.folder(0).appendingPathComponent("0001.png"))

    let queue = h.queue()
    try await queue.start()
    try await h.waitFor(0, .done)
    #expect(h.changes.withLock { $0 }.first.map { $0.1 } == .queued)
    #expect(h.server.count("/c1/1") == 0)
    #expect(h.files.localPages(manga: h.manga, chapter: h.chapters[0])?.count == 5)
}

@Test func aChapterIsNeverDoneWithAPageMissing() async throws {
    let h = try Harness()
    let queue = h.queue()
    try await queue.start()
    // A Cloudflare page served with 200 is not a page.
    h.server.garble("/c1/5")
    try await queue.enqueue([h.id(0)])
    try await h.waitFor(0, .failed)
    #expect(!h.changes.withLock { $0 }.contains { $0.1 == .done })
    #expect(try h.row(0)?.error == ChapterDownloadError.notAnImage(page: 5).errorDescription)
    #expect(!h.exists(h.folder(0).appendingPathComponent("0005.png")))
    #expect(!h.exists(h.folder(0).appendingPathComponent(ChapterDownloadFiles.manifestName)))
    #expect(h.files.localPages(manga: h.manga, chapter: h.chapters[0]) == nil)
}

// MARK: Files

@Test func folderNamesAreSafeForSlashAndJSONIDs() {
    let json = #"{"mangaId":"abc/def","chapterId":"12.5","slug":"../x"}"#
    let name = ChapterDownloadFiles.safeName(json)
    #expect(!name.contains("/") && !name.contains("\"") && !name.contains(":") && !name.hasPrefix("."))
    #expect(name == ChapterDownloadFiles.safeName(json))
    #expect(name != ChapterDownloadFiles.safeName(#"{"mangaId":"abc/def","chapterId":"12.6","slug":"../x"}"#))
    #expect(ChapterDownloadFiles.safeName("c1") == "c1")
    #expect(ChapterDownloadFiles.safeName("8f1c-uuid_2.5") == "8f1c-uuid_2.5")
    #expect(ChapterDownloadFiles.safeName("..") != "..")
    #expect(ChapterDownloadFiles.safeName("a/b") != ChapterDownloadFiles.safeName("a_b"))
    // Capitals would collide with lowercase on a case-insensitive disk.
    #expect(ChapterDownloadFiles.safeName("Chapter-1") != ChapterDownloadFiles.safeName("chapter-1"))
    #expect(ChapterDownloadFiles.safeName(String(repeating: "x", count: 300)).count < 64)

    let files = ChapterDownloadFiles(root: URL(fileURLWithPath: "/tmp/dl"))
    let manga = MangaRecord(sourceID: "mangataro_en", sourceMangaID: json, title: "T")
    let chapter = ChapterRecord(mangaID: 1, sourceChapterID: "../../etc", title: "C")
    let folder = files.directory(manga: manga, chapter: chapter)
    #expect(folder.pathComponents.count == 6)
    #expect(folder.path.hasPrefix("/tmp/dl/mangataro_en/"))
    #expect(ChapterDownloadFiles.pageName(0, ext: "jpg") == "0001.jpg")
    #expect(ChapterDownloadFiles.pageName(1233, ext: "png") == "1234.png")
}

@Test func pageExtensionComesFromMagicBytesThenContentType() {
    let ext = ChapterDownloadFiles.pageExtension
    #expect(ext(Data([0xFF, 0xD8, 0xFF, 0xE0]), nil) == "jpg")
    #expect(ext(png, "image/jpeg") == "png")
    #expect(ext(Data("GIF89a...".utf8), nil) == "gif")
    #expect(ext(Data("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ".utf8), "application/octet-stream") == "webp")
    #expect(ext(Data("\u{0}\u{0}\u{0}\u{1C}ftypavif".utf8), nil) == "avif")
    #expect(ext(Data([1, 2, 3]), "image/webp; charset=binary") == "webp")
    #expect(ext(Data([1, 2, 3]), "IMAGE/JPEG") == "jpg")
    #expect(ext(Data("<!doctype html>".utf8), "text/html") == nil)
    #expect(ext(Data([1, 2, 3]), nil) == nil)
}

@Test func readerOpensDownloadedPagesWithoutAskingTheSource() async throws {
    let h = try Harness()
    let queue = h.queue()
    try await queue.start()
    try await queue.enqueue([h.id(0)])
    try await h.waitFor(0, .done)

    let remoteCalls = Mutex(0)
    let remote: @Sendable () async throws -> [URL] = {
        remoteCalls.withLock { $0 += 1 }
        return [URL(string: "https://img.example/c1/1")!]
    }
    let local = try await h.files.readerPages(manga: h.manga, chapter: h.chapters[0], remote: remote)
    #expect(local.count == 5 && local.allSatisfy(\.isFileURL))
    #expect(local.map(\.lastPathComponent) == ["0001.png", "0002.png", "0003.png", "0004.png", "0005.png"])
    #expect(remoteCalls.withLock { $0 } == 0)

    // A file went missing: the network again.
    try FileManager.default.removeItem(at: local[2])
    let fallback = try await h.files.readerPages(manga: h.manga, chapter: h.chapters[0], remote: remote)
    #expect(fallback == [URL(string: "https://img.example/c1/1")!])
    #expect(remoteCalls.withLock { $0 } == 1)
    // A chapter that was never downloaded.
    _ = try await h.files.readerPages(manga: h.manga, chapter: h.chapters[1], remote: remote)
    #expect(remoteCalls.withLock { $0 } == 2)
}

// MARK: Title screen (downloads step 2)

@Test func progressThrottleSendsAtMostOneUpdatePerInterval() {
    var throttle = ProgressThrottle(interval: 0.25)
    let start = Date(timeIntervalSince1970: 1000)
    // (seconds after start, is the last page) → sent?
    let sent = [(0.0, false), (0.1, false), (0.24, false), (0.25, false), (0.3, false), (0.31, true)].map {
        throttle.shouldPublish(at: start.addingTimeInterval($0.0), isFinal: $0.1)
    }
    // The last page always goes out.
    #expect(sent == [true, false, false, true, false, true])

    // Twenty pages in one second: about four updates plus the final one.
    var burst = ProgressThrottle(interval: 0.25)
    let burstSent = (1...20).filter { page in
        burst.shouldPublish(at: start.addingTimeInterval(Double(page) * 0.05), isFinal: page == 20)
    }
    #expect(burstSent == [1, 6, 11, 16, 20])
}

@Test func throttledQueueSkipsInBetweenCountsButFinishesWithEveryPage() async throws {
    let h = try Harness()
    let queue = h.queue(progressInterval: 3600)
    try await queue.start()
    h.server.hold("/c1/5")
    try await queue.enqueue([h.id(0)])
    try await h.wait("four pages on disk") { h.files.storedPages(in: h.folder(0)).count == 4 }
    // Only the first count (0 of 5) was written; the next would come an hour later.
    #expect(try h.row(0)?.pagesDone == 0 && h.row(0)?.pagesTotal == 5)
    h.server.release("/c1/5")
    try await h.waitFor(0, .done)
    #expect(try h.row(0)?.pagesDone == 5)
}

private func row(_ id: Int64, _ state: ChapterDownloadRecord.State, position: Int64, done: Int = 0, total: Int = 0)
    -> ChapterDownloadRecord
{
    ChapterDownloadRecord(
        chapterID: id, state: state, pagesDone: done, pagesTotal: total, queuedAt: Date(), position: position)
}

@Test func titleSummaryCountsTheBatchAndItsProgress() throws {
    #expect(TitleDownloadSummary(downloads: []) == nil)
    // Done long ago, paused and failed rows alone are not a batch.
    #expect(TitleDownloadSummary(downloads: [row(1, .done, position: 1), row(2, .paused, position: 2), row(3, .failed, position: 3)]) == nil)

    let summary = try #require(TitleDownloadSummary(downloads: [
        row(1, .done, position: 1),  // before the batch
        row(2, .downloading, position: 4, done: 3, total: 4),
        row(3, .done, position: 5),
        row(4, .queued, position: 6),
        row(5, .paused, position: 7),  // not in line
        row(6, .queued, position: 8),
        row(7, .queued, position: 9),
    ]))
    #expect(summary.total == 5)
    #expect(summary.finished == 1)
    #expect(summary.current == 2)
    #expect(summary.isDownloading)
    // (1 finished + 0.75 of one) / 5
    #expect(abs(summary.fraction - 0.35) < 0.0001)

    let waiting = try #require(TitleDownloadSummary(downloads: [row(1, .queued, position: 3), row(2, .queued, position: 4)]))
    #expect(!waiting.isDownloading && waiting.current == 1 && waiting.total == 2 && waiting.fraction == 0)
}

@Test func downloadMenuPicksTheNextUnreadChaptersNotYetDownloaded() {
    // Explicit types: Xcode's type checker gives up on the inferred closure (CI run 50326304628).
    let chapters: [ChapterRecord] = (1...8).map { (n: Int) -> ChapterRecord in
        ChapterRecord(
            id: Int64(n), mangaID: 1, sourceChapterID: "c\(n)", title: "\(n)", number: Double(n),
            isRead: n <= 2, isRemoved: n == 4)
    }
    let page = TitleDetailPage(manga: MangaRecord(sourceID: "s", sourceMangaID: "m", title: "T"), chapters: chapters)
    let downloads: [Int64: ChapterDownloadRecord] = [
        3: row(3, .done, position: 1),
        5: row(5, .queued, position: 2),
        6: row(6, .failed, position: 3),
        7: row(7, .paused, position: 4),
    ]
    // Read 1-2, done 3, removed 4, queued 5 are skipped; failed and paused go back in line.
    #expect(page.chaptersToDownload(limit: 2, downloads: downloads).compactMap(\ChapterRecord.id) == [6, 7])
    #expect(page.chaptersToDownload(limit: 5, downloads: downloads).compactMap(\ChapterRecord.id) == [6, 7, 8])
    #expect(page.chaptersToDownload(limit: nil, downloads: downloads).compactMap(\ChapterRecord.id) == [6, 7, 8])
    #expect(page.chaptersToDownload(limit: nil, unreadOnly: false, downloads: downloads).compactMap(\ChapterRecord.id) == [1, 2, 6, 7, 8])
    #expect(page.chaptersToDownload(limit: 5, downloads: [:]).compactMap(\ChapterRecord.id) == [3, 5, 6, 7, 8])
}

@Test func titleObservationSeesOnlyThatTitlesDownloads() async throws {
    let h = try Harness()
    let other = try await h.db.writer.write { db -> ChapterRecord in
        var manga = MangaRecord(sourceID: "pages_en", sourceMangaID: "title-2", title: "Other")
        try manga.insert(db)
        var chapter = ChapterRecord(mangaID: manga.id!, sourceChapterID: "x1", title: "x1", number: 1)
        try chapter.insert(db)
        return chapter
    }
    try await h.db.writer.write { db in
        try row(h.id(1), .queued, position: 2).insert(db)
        try row(other.id!, .queued, position: 1).insert(db)
        try row(h.id(0), .done, position: 3).insert(db)
    }
    var values = h.db.chapterDownloads(mangaID: h.manga.id!).makeAsyncIterator()
    let first = try await values.next()
    #expect(first?.map(\.chapterID) == [h.id(1), h.id(0)])
}

// MARK: Downloads screen

/// Adds a second title with one chapter "x1"; returns the chapter.
private func addOtherTitle(_ h: Harness, title: String = "Another", inLibrary: Bool = false) async throws -> ChapterRecord {
    try await h.db.writer.write { (db: Database) -> ChapterRecord in
        var manga = MangaRecord(sourceID: "pages_en", sourceMangaID: "title-\(title)", title: title)
        manga.inLibrary = inLibrary
        try manga.insert(db)
        var chapter = ChapterRecord(mangaID: manga.id!, sourceChapterID: "x1", title: "x1", number: 1)
        try chapter.insert(db)
        return chapter
    }
}

@Test func overviewListsTheQueueAcrossTitlesAndSpacePerTitle() async throws {
    let h = try Harness()
    let other = try await addOtherTitle(h)
    try await h.db.writer.write { (db: Database) in
        try row(h.id(0), .done, position: 1, done: 5, total: 5).with(bytes: 500).insert(db)
        try row(other.id!, .downloading, position: 2, done: 1, total: 4).with(bytes: 40).insert(db)
        try row(h.id(1), .queued, position: 3).insert(db)
        try row(h.id(2), .done, position: 4, done: 5, total: 5).with(bytes: 300).insert(db)
    }
    var values = h.db.downloadsOverview().makeAsyncIterator()
    let overview = try #require(try await values.next())
    #expect(overview.queue.map(\DownloadQueueItem.id) == [h.id(0), other.id!, h.id(1), h.id(2)])
    let first = try #require(overview.queue.first)
    #expect(first.mangaID == h.manga.id && first.mangaTitle == "Title" && first.sourceID == "pages_en")
    #expect(first.chapterTitle == "c1" && first.chapterNumber == 1 && first.download.bytes == 500)
    #expect(overview.activeCount == 2)
    #expect(overview.totalBytes == 840)
    // Only finished chapters count on the Downloaded list.
    #expect(overview.titles.count == 1)
    let title = try #require(overview.titles.first)
    #expect(title.id == h.manga.id && title.title == "Title" && title.chapterCount == 2 && title.bytes == 800)
    #expect(try h.db.downloadedChapterIDs(mangaID: h.manga.id!) == [h.id(0), h.id(2)])
    #expect(try h.db.downloadedChapterIDs(mangaID: other.mangaID).isEmpty)
    #expect(try h.db.downloadedChapterIDs(mangaID: h.manga.id!, finishedOnly: false) == [h.id(0), h.id(1), h.id(2)])

    // Clear Finished hides done rows from the queue only.
    try await h.db.clearFinishedDownloads()
    let cleared = try #require(try await values.next())
    #expect(cleared.queue.map(\DownloadQueueItem.id) == [other.id!, h.id(1)])
    #expect(cleared.titles == overview.titles && cleared.totalBytes == 840)
    #expect(try h.row(0)?.state == .done)
}

@Test func reorderSwapsPlacesWithinTheGroupAndTheQueueFollowsIt() async throws {
    let h = try Harness(pageCount: 1)
    let other = try await addOtherTitle(h)
    try await h.db.writer.write { (db: Database) in
        try row(h.id(0), .queued, position: 1).insert(db)
        try row(other.id!, .queued, position: 2).insert(db)
        try row(h.id(1), .queued, position: 3).insert(db)
        try row(h.id(2), .queued, position: 4).insert(db)
    }
    let queue = h.queue()
    // This title's chapters, last first: they take its places 1, 3, 4; the other title keeps 2.
    try await queue.reorder([h.id(2), h.id(1), h.id(0), 999])
    let positions: [Int64?] = try [h.row(2)?.position, h.row(1)?.position, h.row(0)?.position]
    #expect(positions == [1, 3, 4])
    #expect(try h.db.chapterDownload(chapterID: other.id!)?.position == 2)

    try await queue.start()
    try await h.waitFor(0, .done)
    #expect(h.source.listCalls.withLock { $0 } == ["c3", "x1", "c2", "c1"])
}

@Test func badgeObservationsCountActiveDownloadsAndTitlesWithDownloads() async throws {
    let h = try Harness()
    let other = try await addOtherTitle(h)
    var counts = h.db.activeDownloadCount().makeAsyncIterator()
    var titles = h.db.downloadedMangaIDs().makeAsyncIterator()
    #expect(try await counts.next() == 0)
    #expect(try await titles.next() == Set<Int64>())

    try await h.db.writer.write { (db: Database) in
        try row(h.id(0), .queued, position: 1).insert(db)
        try row(h.id(1), .downloading, position: 2).insert(db)
        try row(h.id(2), .paused, position: 3).insert(db)
        try row(other.id!, .done, position: 4).insert(db)
    }
    #expect(try await counts.next() == 2)
    #expect(try await titles.next() == [other.mangaID])
}

@Test func libraryDownloadedFilterKeepsTitlesWithAFinishedChapter() async throws {
    let h = try Harness()
    _ = try await addOtherTitle(h, title: "Another", inLibrary: true)
    try await h.db.writer.write { (db: Database) in
        try db.execute(sql: "UPDATE manga SET inLibrary = 1 WHERE id = ?", arguments: [h.manga.id!])
        try row(h.id(0), .queued, position: 1).insert(db)
    }
    let query = LibraryQuery(downloadedOnly: true)
    #expect(try h.db.libraryPage(query).items.isEmpty)
    #expect(try h.db.libraryPage(LibraryQuery()).items.count == 2)
    try await h.db.writer.write { (db: Database) in
        try db.execute(sql: "UPDATE chapter_download SET state = 'done' WHERE chapterID = ?", arguments: [h.id(0)])
    }
    #expect(try h.db.libraryPage(query).items.map(\LibraryEntry.title) == ["Title"])
}

private extension ChapterDownloadRecord {
    func with(bytes: Int64) -> ChapterDownloadRecord {
        var copy = self
        copy.bytes = bytes
        return copy
    }
}

@Test func queueGroupsFollowTheLineAndComputeMoves() async throws {
    let h = try Harness()
    let other = try await addOtherTitle(h)
    try await h.db.writer.write { (db: Database) in
        try row(h.id(0), .done, position: 1).insert(db)
        try row(other.id!, .queued, position: 2).insert(db)
        try row(h.id(1), .downloading, position: 3).insert(db)
        try row(h.id(2), .queued, position: 4).insert(db)
    }
    var values = h.db.downloadsOverview().makeAsyncIterator()
    let overview = try #require(try await values.next())
    let groups: [DownloadQueueGroup] = overview.groups
    #expect(groups.map(\DownloadQueueGroup.id) == [h.manga.id!, other.mangaID])
    let group = try #require(groups.first)
    #expect(group.items.map(\DownloadQueueItem.id) == [h.id(0), h.id(1), h.id(2)])
    #expect(group.items.first?.chapterLabel == "Ch. 1 · c1")
    // The done chapter does not move.
    #expect(group.movableIDs == [h.id(1), h.id(2)])
    #expect(group.order(moving: h.id(2), by: -1) == [h.id(2), h.id(1)])
    #expect(group.order(moving: h.id(1), by: -1) == nil)
    #expect(group.order(moving: h.id(2), by: 1) == nil)
    #expect(group.order(moving: h.id(0), by: 1) == nil)
    #expect(group.order(moving: h.id(1), onto: h.id(2)) == [h.id(2), h.id(1)])
    #expect(group.order(moving: other.id!, onto: h.id(1)) == nil)
}

// MARK: Download settings

private func allDownloads(_ h: Harness) throws -> [ChapterDownloadRecord] {
    try h.db.writer.read { (db: Database) -> [ChapterDownloadRecord] in
        try ChapterDownloadRecord.order(Column("position")).fetchAll(db)
    }
}

private func chapterID(_ h: Harness, mangaID: Int64, _ sourceChapterID: String) throws -> Int64? {
    try h.db.writer.read { (db: Database) -> Int64? in
        try Int64.fetchOne(
            db, sql: "SELECT id FROM chapter WHERE mangaID = ? AND sourceChapterID = ?",
            arguments: [mangaID, sourceChapterID])
    }
}

private func runUpdate(_ h: Harness, downloadNew: DownloadQueue?) async {
    for await _ in h.db.updateLibrary(sources: SourceRegistry([h.source]), downloadNew: downloadNew) {}
}

@Test func updateLibraryQueuesNewChaptersOfLibraryTitlesOnlyWhenAsked() async throws {
    let h = try Harness(pageCount: 1)
    let other = try await addOtherTitle(h, title: "Not in library")
    let mangaID = try #require(h.manga.id)
    try await h.db.writer.write { (db: Database) in
        try db.execute(sql: "UPDATE manga SET inLibrary = 1 WHERE id = ?", arguments: [mangaID])
        try row(h.id(0), .done, position: 1, done: 1, total: 1).insert(db)
    }
    let infos: [ChapterInfo] = (1...4).map { (n: Int) -> ChapterInfo in ChapterInfo(id: "c\(n)", title: "c\(n)", number: Double(n)) }
    let queue = h.queue()

    // Toggle off: c4 is added but nothing goes in line.
    h.source.listed.withLock { $0 = infos }
    await runUpdate(h, downloadNew: nil)
    let c4 = try #require(try chapterID(h, mangaID: mangaID, "c4"))
    #expect(try allDownloads(h).map(\ChapterDownloadRecord.chapterID) == [h.id(0)])

    // Toggle on: only this run's new chapters, in number order, listed twice by the source.
    let more: [ChapterInfo] = [ChapterInfo(id: "c6", title: "c6", number: 6), ChapterInfo(id: "c5", title: "c5", number: 5)]
    h.source.listed.withLock { $0 = infos + more + more }
    await runUpdate(h, downloadNew: queue)
    let c5 = try #require(try chapterID(h, mangaID: mangaID, "c5"))
    let c6 = try #require(try chapterID(h, mangaID: mangaID, "c6"))
    let rows = try allDownloads(h)
    #expect(rows.map(\ChapterDownloadRecord.chapterID) == [h.id(0), c5, c6])
    #expect(rows.map(\ChapterDownloadRecord.state) == [.done, .queued, .queued])
    #expect(!rows.contains { (row: ChapterDownloadRecord) -> Bool in row.chapterID == c4 })
    // The title outside the library is never refreshed, so nothing of it is queued.
    #expect(try chapterID(h, mangaID: other.mangaID, "c5") == nil)

    // Nothing new: no duplicates, the finished chapter is left alone.
    await runUpdate(h, downloadNew: queue)
    #expect(try allDownloads(h) == rows)
}

@Test func deleteAfterReadKeepsTheOpenChapterAndUnfinishedDownloads() async throws {
    let h = try Harness(pageCount: 1, chapterIDs: ["c1", "c2", "c3", "c4"])
    let queue = h.queue()
    try await queue.start()
    try await queue.enqueue([h.id(0), h.id(1), h.id(2)])
    for index in 0..<3 { try await h.waitFor(index, .done) }
    try await h.db.writer.write { (db: Database) in try row(h.id(3), .paused, position: 9).insert(db) }
    try await h.db.setRead(true, chapterIDs: [h.id(0), h.id(1), h.id(3)])

    // c2 is open in the reader: only c1 goes.
    #expect(try await queue.deleteReadDownloads(mangaID: h.manga.id!, keeping: h.id(1)) == 1)
    #expect(try h.row(0) == nil && !h.exists(h.folder(0)))
    #expect(try h.row(1)?.state == .done && h.exists(h.folder(1)))
    #expect(try h.row(2)?.state == .done && h.exists(h.folder(2)))
    #expect(try h.row(3)?.state == .paused)

    // The reader closed.
    #expect(try await queue.deleteReadDownloads(mangaID: h.manga.id!) == 1)
    #expect(try h.row(1) == nil && !h.exists(h.folder(1)))
    #expect(try h.row(2)?.state == .done)
}

@Test func raisingTheChapterLimitStartsMoreDownloadsAtOnce() async throws {
    let h = try Harness(pageCount: 1)
    for name in ["c1", "c2", "c3"] { h.server.hold("/\(name)/1") }
    let queue = h.queue(maxConcurrentChapters: 1)
    try await queue.start()
    try await queue.enqueue([h.id(0), h.id(1), h.id(2)])
    try await h.waitFor(0, .downloading)
    try await Task.sleep(for: .milliseconds(50))
    #expect(try h.row(1)?.state == .queued && h.row(2)?.state == .queued)

    await queue.setMaxConcurrentChapters(3)
    #expect(await queue.maxConcurrentChapters == 3)
    try await h.waitFor(1, .downloading)
    try await h.waitFor(2, .downloading)

    for name in ["c1", "c2", "c3"] { h.server.release("/\(name)/1") }
    for index in 0..<3 { try await h.waitFor(index, .done) }
}

@Test func deleteAllStopsTheQueueAndRemovesEveryFileAndRow() async throws {
    let h = try Harness(pageCount: 1)
    let queue = h.queue(maxConcurrentChapters: 2)
    try await queue.start()
    try await queue.enqueue([h.id(0), h.id(1)])
    try await h.waitFor(1, .done)
    h.server.hold("/c3/1")
    try await queue.enqueue([h.id(2)])
    try await h.waitFor(2, .downloading)
    #expect(h.files.spaceUsed() > 0)

    try await queue.deleteAll()
    #expect(try allDownloads(h).isEmpty)
    let left = try FileManager.default.contentsOfDirectory(atPath: h.files.root.path)
    #expect(left.isEmpty)
    #expect(h.changes.withLock { $0 }.contains { (change: (Int64, ChapterDownloadRecord.State?)) -> Bool in
        change.0 == h.id(2) && change.1 == nil
    })

    // The queue still works afterwards.
    h.server.release("/c3/1")
    try await queue.enqueue([h.id(0)])
    try await h.waitFor(0, .done)
    #expect(h.exists(h.folder(0)))
}
