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

    init(pageCount: Int = 5) { self.pageCount = pageCount }

    func popular(page: Int) async throws -> Page<MangaSummary> { throw SourceError.unsupported("popular") }
    func latest(page: Int) async throws -> Page<MangaSummary> { throw SourceError.unsupported("latest") }
    func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary> {
        throw SourceError.unsupported("search")
    }
    func detail(mangaID: String) async throws -> MangaDetail { throw SourceError.unsupported("detail") }
    func chapters(mangaID: String) async throws -> [ChapterInfo] { [] }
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
    }
    let state = Mutex(State())

    var requests: [URLRequest] { state.withLock { $0.requests } }
    func hold(_ path: String) { state.withLock { _ = $0.held.insert(path) } }
    func release(_ path: String) { state.withLock { _ = $0.held.remove(path) } }
    /// The next `times` requests for `path` answer HTTP 500.
    func fail(_ path: String, times: Int = 1) { state.withLock { $0.failures[path] = times } }
    func garble(_ path: String) { state.withLock { _ = $0.garbled.insert(path) } }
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

    func queue(maxConcurrentChapters: Int = 1) -> DownloadQueue {
        DownloadQueue(
            database: db, files: files, sources: SourceRegistry([source]), fetch: server.fetch,
            maxConcurrentChapters: maxConcurrentChapters, pagesPerChapter: 3,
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
    #expect(try queue.read { try AppDatabase.migrator.appliedIdentifiers($0) }.contains("v5"))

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
