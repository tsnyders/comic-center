import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import GRDB
import Testing
@testable import YomiCore

// MARK: Layout

@Test func singlePagesTurnOneAtATime() {
    let layout = ReaderLayout(pageCount: 5, mode: .leftToRight, spread: false)
    #expect(layout.spread(containing: 2) == [2])
    #expect(layout.next(after: 2) == 3)
    #expect(layout.next(after: 4) == nil)
    #expect(layout.previous(before: 0) == nil)
    #expect(layout.previous(before: 3) == 2)
    #expect(layout.label(for: 6) == "5 / 5")
    #expect(layout.isAtEnd(4))
    #expect(!layout.isAtEnd(3))
}

@Test func spreadsPairPagesLikeABook() {
    let layout = ReaderLayout(pageCount: 20, mode: .leftToRight, spread: true)
    #expect(layout.spread(containing: 7) == [6, 7])
    #expect(layout.label(for: 7) == "7–8 / 20")
    #expect(layout.next(after: 7) == 8)
    #expect(layout.previous(before: 7) == 4)
    #expect(layout.lastVisible(6) == 7)
    #expect(layout.progress(at: 6) == 0.4)
    // An odd page count ends on a single page.
    let odd = ReaderLayout(pageCount: 5, mode: .leftToRight, spread: true)
    #expect(odd.spread(containing: 4) == [4])
    #expect(odd.label(for: 4) == "5 / 5")
    #expect(odd.next(after: 2) == 4)
    #expect(odd.isAtEnd(4))
    #expect(!odd.isAtEnd(2))
}

@Test func rightToLeftPutsTheFirstPageOnTheRightAndTurnsLeft() {
    let rtl = ReaderLayout(pageCount: 4, mode: .rightToLeft, spread: true)
    #expect(rtl.spread(containing: 0) == [0, 1])
    #expect(rtl.screenOrder(containing: 0) == [1, 0])
    #expect(rtl.direction(.left) == .forward)
    #expect(rtl.direction(.right) == .backward)
    let ltr = ReaderLayout(pageCount: 4, mode: .leftToRight, spread: true)
    #expect(ltr.screenOrder(containing: 0) == [0, 1])
    #expect(ltr.direction(.right) == .forward)
    #expect(ltr.direction(.left) == .backward)
}

@Test func verticalNeverUsesSpreads() {
    let layout = ReaderLayout(pageCount: 6, mode: .vertical, spread: true)
    #expect(!layout.usesSpreads)
    #expect(!layout.isPaged)
    #expect(layout.spread(containing: 3) == [3])
    #expect(layout.direction(.right) == .forward)
}

@Test func emptyChapterHasNoPages() {
    let layout = ReaderLayout(pageCount: 0, mode: .rightToLeft, spread: true)
    #expect(layout.spread(containing: 0).isEmpty)
    #expect(layout.next(after: 0) == nil)
    #expect(layout.previous(before: 0) == nil)
    #expect(layout.label(for: 0) == "0 / 0")
    #expect(!layout.isAtEnd(0))
    #expect(layout.pagesToKeep(around: 0).isEmpty)
}

@Test func keepsPagesOnScreenThenAheadThenBehind() {
    let single = ReaderLayout(pageCount: 10, mode: .rightToLeft, spread: false)
    #expect(single.pagesToKeep(around: 5) == [5, 6, 7, 8, 9, 4, 3])
    #expect(single.pagesToKeep(around: 0) == [0, 1, 2, 3, 4])
    #expect(single.pagesToKeep(around: 9) == [9, 8, 7])
    let spread = ReaderLayout(pageCount: 10, mode: .leftToRight, spread: true)
    #expect(spread.pagesToKeep(around: 5) == [4, 5, 6, 7, 8, 9, 3, 2])
}

@Test func decodeSizeFitsTheBoxAndNeverUpscales() {
    // Small pages stay as they are.
    #expect(PageDecodeSize.longestSide(width: 800, height: 1200, maxWidth: 2000, maxHeight: 3000) == 1200)
    // A big scan is fitted into the paged box.
    #expect(PageDecodeSize.longestSide(width: 4000, height: 6000, maxWidth: 2000, maxHeight: 2400) == 2400)
    // A long strip keeps its length but not an absurd pixel count.
    #expect(PageDecodeSize.longestSide(width: 800, height: 9000, maxWidth: 1600, maxHeight: nil) == 9000)
    let capped = PageDecodeSize.longestSide(width: 1000, height: 40000, maxWidth: 1600, maxHeight: nil, maxPixels: 10_000_000)
    #expect(capped == 20000)
    #expect(PageDecodeSize.longestSide(width: 0, height: 0, maxWidth: 100, maxHeight: 100) == 1)
}

// MARK: Chapters

private func page(_ chapters: [ChapterRecord], lastChapterID: String? = nil) -> TitleDetailPage {
    TitleDetailPage(manga: MangaRecord(id: 1, sourceID: "s", sourceMangaID: "m", title: "T", lastChapterID: lastChapterID), chapters: chapters)
}

private func chapter(_ id: Int64, removed: Bool = false, read: Bool = false, lastPage: Int = 0) -> ChapterRecord {
    ChapterRecord(
        id: id, mangaID: 1, sourceChapterID: "c\(id)", title: "", number: Double(id),
        isRead: read, lastPageRead: lastPage, isRemoved: removed)
}

@Test func nextAndPreviousChapterSkipRemovedOnes() {
    let title = page([chapter(1), chapter(2, removed: true), chapter(3), chapter(4)])
    #expect(title.chapter(1, from: 1)?.id == 3)
    #expect(title.chapter(-1, from: 3)?.id == 1)
    #expect(title.chapter(1, from: 4) == nil)
    #expect(title.chapter(-1, from: 1) == nil)
    // A removed chapter that is open still has neighbours.
    #expect(title.chapter(1, from: 2)?.id == 3)
    #expect(title.chapter(1, from: 99) == nil)
}

@Test func readerOpensTheAskedChapterElseContinue() {
    let title = page([chapter(1, read: true), chapter(2), chapter(3)], lastChapterID: "c1")
    #expect(title.readerChapter(id: 3)?.id == 3)
    #expect(title.readerChapter(id: nil)?.id == 2)
    #expect(title.readerChapter(id: 42)?.id == 2)
    #expect(page([]).readerChapter(id: nil) == nil)
}

@Test func startPageResumesUnfinishedChapters() {
    #expect(chapter(1, lastPage: 7).readerStartPage(pageCount: 20) == 7)
    #expect(chapter(1, lastPage: 30).readerStartPage(pageCount: 20) == 19)
    #expect(chapter(1, read: true, lastPage: 19).readerStartPage(pageCount: 20) == 0)
    #expect(chapter(1, lastPage: 5).readerStartPage(pageCount: 0) == 0)
}

@Test func readerTitleShowsTheNumberOnce() {
    var c = chapter(142)
    #expect(c.readerTitle == "Ch. 142")
    c.title = "Chapter 142"
    #expect(c.readerTitle == "Ch. 142")
    c.title = "Arise"
    #expect(c.readerTitle == "Ch. 142 · Arise")
    c.number = nil
    #expect(c.readerTitle == "Arise")
}

// MARK: Progress

@Test func readingToTheEndMarksTheChapterReadAndAddsItToHistory() throws {
    let db = try AppDatabase.inMemory()
    let ids = try db.writer.write { db -> [Int64] in
        var manga = MangaRecord(sourceID: "fake_en", sourceMangaID: "m", title: "T", inLibrary: true)
        try manga.insert(db)
        return try (1...2).map { number in
            var row = ChapterRecord(mangaID: manga.id!, sourceChapterID: "c\(number)", title: "", number: Double(number))
            try row.insert(db)
            return row.id!
        }
    }
    let opened = Date(timeIntervalSince1970: 1_000)
    let finished = Date(timeIntervalSince1970: 2_000)

    // Opening the chapter puts it in History with its page count.
    try db.saveProgress(chapterID: ids[0], page: 0, finished: false, pageCount: 20, at: opened)
    var row = try #require(try db.writer.read { try ChapterRecord.fetchOne($0, key: ids[0]) })
    #expect(!row.isRead)
    #expect(row.pageCount == 20)
    #expect(row.readAt == opened)
    #expect(try db.history().map(\.chapter.id) == [ids[0]])

    try db.saveProgress(chapterID: ids[0], page: 9, finished: false, at: opened)
    row = try #require(try db.writer.read { try ChapterRecord.fetchOne($0, key: ids[0]) })
    #expect(row.progressText == "Page 10 of 20")

    try db.saveProgress(chapterID: ids[0], page: 19, finished: true, pageCount: 20, at: finished)
    row = try #require(try db.writer.read { try ChapterRecord.fetchOne($0, key: ids[0]) })
    #expect(row.isRead)
    #expect(row.readAt == finished)
    #expect(try db.unreadCount(mangaID: row.mangaID) == 1)

    // Reading it again from the start keeps it read; Continue moves on to chapter 2.
    try db.saveProgress(chapterID: ids[0], page: 0, finished: false, at: finished)
    let title = try #require(try db.titleDetailPage(mangaID: row.mangaID))
    #expect(title.chapters[0].isRead)
    #expect(title.resume?.chapter.id == ids[1])
}

// MARK: Page downloads

@Test func pageRequestsCarryTheSourceHeaders() async throws {
    let seen = RequestLog()
    let downloader = PageDownloader { request in
        seen.append(request)
        return Data([1, 2, 3])
    }
    let url = URL(string: "https://img.example/p1.jpg")!
    let data = try await downloader.data(for: url, source: AllMangaSource())
    #expect(data == Data([1, 2, 3]))
    let request = try #require(seen.requests.first)
    #expect(request.value(forHTTPHeaderField: "Referer") == "https://allmanga.to/")
    #expect(request.value(forHTTPHeaderField: "User-Agent")?.hasPrefix("Mozilla/5.0") == true)

    _ = try await downloader.data(for: url, source: nil)
    #expect(seen.requests.last?.value(forHTTPHeaderField: "User-Agent") == Covers.fallbackUserAgent)
}

@Test func pageDownloadFailuresHaveReadableMessages() async throws {
    let downloader = PageDownloader { request in
        if request.url?.lastPathComponent == "empty" { return Data() }
        throw HTTPStatusError(status: 404, url: request.url)
    }
    await #expect(throws: HTTPStatusError(status: 404, url: URL(string: "https://x.example/a"))) {
        try await downloader.data(for: URL(string: "https://x.example/a")!, source: nil)
    }
    await #expect(throws: URLError.self) {
        try await downloader.data(for: URL(string: "https://x.example/empty")!, source: nil)
    }
    #expect(HTTPStatusError(status: 404, url: nil).localizedDescription == "The site no longer has this (HTTP 404).")
}

@Test func pageDownloadsRunAFewAtATime() async throws {
    let counter = ConcurrencyCounter()
    let downloader = PageDownloader(maxConcurrentDownloads: 2) { _ in
        await counter.enter()
        try await Task.sleep(for: .milliseconds(20))
        await counter.leave()
        return Data([0])
    }
    try await withThrowingTaskGroup(of: Data.self) { group in
        for index in 0..<6 {
            group.addTask { try await downloader.data(for: URL(string: "https://x.example/\(index)")!, source: nil) }
        }
        for try await _ in group {}
    }
    #expect(await counter.peak == 2)
}

private final class RequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [URLRequest] = []
    func append(_ request: URLRequest) { lock.withLock { log.append(request) } }
    var requests: [URLRequest] { lock.withLock { log } }
}

private actor ConcurrencyCounter {
    private var running = 0
    private(set) var peak = 0
    func enter() {
        running += 1
        peak = max(peak, running)
    }
    func leave() { running -= 1 }
}
