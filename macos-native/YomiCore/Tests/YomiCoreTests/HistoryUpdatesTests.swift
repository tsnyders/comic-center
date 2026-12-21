import Foundation
import GRDB
import Testing
@testable import YomiCore

private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

/// Inserts a title with the given chapters; returns the title's row id.
@discardableResult
private func insertTitle(
    _ db: AppDatabase, _ title: String, sourceID: String = "fake_en", inLibrary: Bool = true,
    dateAdded: Date? = date(100), chapters: [ChapterRecord] = []
) throws -> Int64 {
    try db.writer.write { db in
        var manga = MangaRecord(
            sourceID: sourceID, sourceMangaID: title, title: title, inLibrary: inLibrary, dateAdded: dateAdded)
        try manga.insert(db)
        for var chapter in chapters {
            chapter.mangaID = manga.id!
            try chapter.insert(db)
        }
        return manga.id!
    }
}

private func chapter(
    _ id: String, _ number: Double, readAt: Date? = nil, fetched: Date? = nil, removed: Bool = false
) -> ChapterRecord {
    ChapterRecord(
        mangaID: 0, sourceChapterID: id, title: "Chapter \(id)", number: number,
        readAt: readAt, dateFetched: fetched, isRemoved: removed)
}

// MARK: History

@Test func historyListsReadChaptersNewestFirstAndSearches() async throws {
    let db = try AppDatabase.inMemory()
    try insertTitle(db, "Frieren", inLibrary: false, chapters: [
        chapter("1", 1, readAt: date(10)), chapter("2", 2, readAt: date(30)), chapter("3", 3)])
    try insertTitle(db, "Dandadan", chapters: [chapter("1", 1, readAt: date(20))])

    let all = try await db.writer.read { try AppDatabase.history($0, search: "", limit: 10) }
    #expect(all.map(\.manga.title) == ["Frieren", "Dandadan", "Frieren"])
    #expect(all.map(\.chapter.number) == [2, 1, 1])

    let found = try await db.writer.read { try AppDatabase.history($0, search: " frie ", limit: 10) }
    #expect(found.map(\.chapter.number) == [2, 1])
    let limited = try await db.writer.read { try AppDatabase.history($0, search: "", limit: 1) }
    #expect(limited.count == 1)
    let percent = try await db.writer.read { try AppDatabase.history($0, search: "%", limit: 10) }
    #expect(percent.isEmpty)
}

@Test func historyRemovalKeepsReadState() async throws {
    let db = try AppDatabase.inMemory()
    var read = chapter("1", 1, readAt: date(10))
    read.isRead = true
    try insertTitle(db, "Frieren", chapters: [read, chapter("2", 2, readAt: date(20))])
    var items = db.historyItems().makeAsyncIterator()
    let first = try #require(try await items.next())
    #expect(first.count == 2)

    try await db.removeFromHistory(chapterID: first[1].id)
    let afterRemove = try #require(try await items.next())
    #expect(afterRemove.map(\.chapter.number) == [2])
    let kept = try await db.writer.read { try ChapterRecord.fetchOne($0, key: first[1].id) }
    #expect(kept?.isRead == true && kept?.readAt == nil)

    try await db.clearHistory()
    #expect(try await items.next()?.isEmpty == true)
}

// MARK: Updates

@Test func updatesListChaptersFetchedAfterTheTitleJoinedTheLibrary() async throws {
    let db = try AppDatabase.inMemory()
    try insertTitle(db, "Frieren", dateAdded: date(100), chapters: [
        chapter("1", 1, fetched: date(50)),               // fetched before Add to Library
        chapter("2", 2),                                  // from a backup
        chapter("3", 3, fetched: date(200)),
        chapter("4", 4, fetched: date(300)),
        chapter("5", 5, fetched: date(400), removed: true),
    ])
    try insertTitle(db, "Dandadan", dateAdded: date(100), chapters: [chapter("9", 9, fetched: date(250))])
    try insertTitle(db, "Browsed", inLibrary: false, dateAdded: nil, chapters: [chapter("1", 1, fetched: date(500))])

    let all = try await db.writer.read { try AppDatabase.newChapters($0, search: "", limit: 10) }
    #expect(all.map { "\($0.manga.title) \($0.chapter.sourceChapterID)" } == ["Frieren 4", "Dandadan 9", "Frieren 3"])
    let found = try await db.writer.read { try AppDatabase.newChapters($0, search: "DAN", limit: 10) }
    #expect(found.map(\.chapter.sourceChapterID) == ["9"])
}

@Test func updatesFollowReadMarks() async throws {
    let db = try AppDatabase.inMemory()
    let id = try insertTitle(db, "Frieren", chapters: [chapter("3", 3, fetched: date(200))])
    var updates = db.newChapters().makeAsyncIterator()
    let first = try #require(try await updates.next()?.first)
    #expect(!first.chapter.isRead)
    try await db.setRead(true, chapterIDs: [first.id])
    #expect(try await updates.next()?.first?.chapter.isRead == true)
    _ = id
}

@Test func migrationV3IndexesDateFetched() throws {
    let queue = try DatabaseQueue()
    try AppDatabase.migrator.migrate(queue, upTo: "v2")
    try queue.write { db in
        try db.execute(sql: """
            INSERT INTO manga (id, sourceKey, sourceID, sourceMangaID, title) VALUES (1, 'a::m', 'fake_en', 'm', 'A');
            INSERT INTO chapter (mangaID, sourceChapterID, title, dateFetched) VALUES (1, 'c1', 'One', 5);
            """)
    }
    _ = try AppDatabase(queue) // runs v3
    let indexes = try queue.read { try $0.indexes(on: "chapter") }
    #expect(indexes.contains { $0.name == "chapter_on_dateFetched" && $0.columns == ["dateFetched"] })
    #expect(try queue.read { try ChapterRecord.fetchCount($0) } == 1)
}

// MARK: Day sections

@Test func daySectionsGroupConsecutiveItemsByDay() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    let day: TimeInterval = 86_400
    let items: [(String, Date?)] = [
        ("a", date(3 * day + 50)), ("b", date(3 * day + 10)), ("c", date(day + 5)), ("d", nil), ("e", date(day)),
    ]
    let sections = DaySection.byDay(items, calendar: calendar) { $0.1 }
    #expect(sections.map(\.day) == [date(3 * day), date(day), calendar.startOfDay(for: .distantPast), date(day)])
    #expect(sections.map { $0.items.map(\.0) } == [["a", "b"], ["c"], ["d"], ["e"]])
}

@Test func daySectionTitlesNameTodayAndYesterday() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
    let now = date(1_765_000_000) // 2025-12-06
    let today = calendar.startOfDay(for: now)
    #expect(DaySection<Int>.title(for: today, now: now, calendar: calendar) == "Today")
    #expect(DaySection<Int>.title(for: today.addingTimeInterval(-86_400), now: now, calendar: calendar) == "Yesterday")
    let older = DaySection<Int>.title(for: today.addingTimeInterval(-3 * 86_400), now: now, calendar: calendar)
    #expect(older != "Today" && older != "Yesterday" && older.contains("3"))
    let lastYear = DaySection<Int>.title(for: today.addingTimeInterval(-400 * 86_400), now: now, calendar: calendar)
    #expect(lastYear.contains("2024"))
}

// MARK: Update Library

@Test func libraryUpdateIsDueAfterTheInterval() {
    let now = date(100_000)
    #expect(LibraryUpdateSchedule.isDue(lastRun: nil, everyHours: 12, now: now))
    #expect(!LibraryUpdateSchedule.isDue(lastRun: now.addingTimeInterval(-3600), everyHours: 12, now: now))
    #expect(LibraryUpdateSchedule.isDue(lastRun: now.addingTimeInterval(-12 * 3600), everyHours: 12, now: now))
    #expect(LibraryUpdateSchedule.isDue(lastRun: now.addingTimeInterval(60), everyHours: 12, now: now))
}

@Test func updateLibraryRefreshesEveryTitleItCanAndCollectsFailures() async throws {
    let db = try AppDatabase.inMemory()
    try insertTitle(db, "Alpha", chapters: [chapter("1", 1, fetched: date(50))])
    try insertTitle(db, "Beta", sourceID: "broken_en")
    try insertTitle(db, "Gamma", sourceID: "missing_en")
    try insertTitle(db, "Delta", inLibrary: false)
    let fine = FakeSource(
        detail: MangaDetail(id: "Alpha", title: "Alpha"),
        chapterList: [ChapterInfo(id: "1", title: "One", number: 1), ChapterInfo(id: "2", title: "Two", number: 2),
                      ChapterInfo(id: "3", title: "Three", number: 3)])
    let broken = FakeSource(
        id: "broken_en", detail: MangaDetail(id: "Beta", title: "Beta"), chapterList: [],
        failure: SourceError.unsupported("chapters"))

    var last = LibraryUpdateProgress()
    var reports = 0
    for await progress in db.updateLibrary(sources: SourceRegistry([fine, broken]), concurrency: 2, at: date(500)) {
        #expect(progress.done >= last.done)
        last = progress
        reports += 1
    }
    #expect(reports == 3) // start, then once per refreshed title
    #expect(last.total == 2 && last.done == 2 && last.fraction == 1)
    #expect(last.skipped == 1)
    #expect(last.newChapters == 2)
    #expect(last.failures.map(\.title) == ["Beta"])

    let fresh = try await db.writer.read { try AppDatabase.newChapters($0, search: "", limit: 10) }
    #expect(fresh.map(\.chapter.sourceChapterID) == ["3", "2"])
}

@Test func emptyLibraryUpdateFinishesAtOnce() async throws {
    let db = try AppDatabase.inMemory()
    var all: [LibraryUpdateProgress] = []
    for await progress in db.updateLibrary(sources: SourceRegistry([])) { all.append(progress) }
    #expect(all.count == 1 && all[0].total == 0 && all[0].fraction == 1)
}

// MARK: Reading mode default

@Test func preferredReadingModeSitsBetweenTheTitleAndTheSource() {
    var manga = MangaRecord(sourceID: "asurascans_en", sourceMangaID: "m", title: "T")
    #expect(manga.effectiveReadingMode(preferred: nil) == .vertical)
    #expect(manga.effectiveReadingMode(preferred: .leftToRight) == .leftToRight)
    manga.readingMode = .rightToLeft
    #expect(manga.effectiveReadingMode(preferred: .leftToRight) == .rightToLeft)
}
