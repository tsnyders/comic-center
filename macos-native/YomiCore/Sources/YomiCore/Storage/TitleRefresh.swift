import Foundation
import GRDB

/// What a refresh from the source changed.
public struct TitleRefreshResult: Sendable, Hashable {
    /// Chapters the database did not have.
    public var added: Int
    /// Chapters the source no longer lists; flagged `isRemoved`, never deleted.
    public var removed: Int
    /// The new chapters' row ids, in chapter-number order (unnumbered ones last).
    public var addedChapterIDs: [Int64] = []

    public init(added: Int = 0, removed: Int = 0) {
        self.added = added
        self.removed = removed
    }
}

public enum TitleRefreshError: Error, Equatable, LocalizedError {
    case titleNotFound
    case sourceUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .titleNotFound: "This title is no longer in the database."
        case .sourceUnavailable(let id): "The source of this title (\(id)) is not available on the Mac."
        }
    }
}

extension AppDatabase {
    /// Fetches a title's detail and chapters from its source, then merges them in
    /// (`merge(detail:chapters:into:at:)`). The network work happens before the write,
    /// so the database is never locked while waiting on the source.
    @discardableResult
    public func refreshTitle(mangaID: Int64, sources: SourceRegistry, at date: Date = Date()) async throws -> TitleRefreshResult {
        guard let manga = try await writer.read({ try MangaRecord.fetchOne($0, key: mangaID) }) else {
            throw TitleRefreshError.titleNotFound
        }
        guard let source = sources[manga.sourceID] else {
            throw TitleRefreshError.sourceUnavailable(manga.sourceID)
        }
        async let detail = source.detail(mangaID: manga.sourceMangaID)
        async let chapters = source.chapters(mangaID: manga.sourceMangaID)
        let (newDetail, newChapters) = try await (detail, chapters)
        return try await writer.write { db in
            try Self.merge(db, detail: newDetail, chapters: newChapters, into: mangaID, at: date)
        }
    }

    /// Merges a source's view of a title into the database, in one transaction:
    /// - metadata is replaced, except that empty values from the source keep what is stored;
    /// - new chapters are inserted with `dateFetched = date`;
    /// - existing chapters take the source's title, number and links but keep their read state,
    ///   progress, history and upload date;
    /// - a new id whose number matches exactly one chapter the source dropped takes over that
    ///   row, so a re-keyed chapter (an Android backup's rounded Asura id) keeps its read state;
    /// - chapters the source no longer lists are flagged `isRemoved`. An empty chapter list
    ///   removes nothing: it is far more often a source hiccup than a wiped title.
    static func merge(
        _ db: Database, detail: MangaDetail, chapters: [ChapterInfo], into mangaID: Int64, at date: Date
    ) throws -> TitleRefreshResult {
        guard var manga = try MangaRecord.fetchOne(db, key: mangaID) else { throw TitleRefreshError.titleNotFound }
        manga.apply(detail)
        manga.updatedAt = date

        var stored = try ChapterRecord.filter(Column("mangaID") == mangaID).fetchAll(db)
        var indexByID = [String: Int]()
        for (i, chapter) in stored.enumerated() { indexByID[chapter.sourceChapterID] = i }

        // The source's chapters, first occurrence of each id only (the UNIQUE key would reject repeats).
        var seen = Set<String>()
        let incoming = chapters.filter { seen.insert($0.id).inserted }

        // Stored chapters the source dropped, by number: candidates for a re-keyed id.
        var droppedByNumber = [Double: [Int]]()
        for (i, chapter) in stored.enumerated() where !seen.contains(chapter.sourceChapterID) {
            if let number = chapter.number { droppedByNumber[number, default: []].append(i) }
        }

        var result = TitleRefreshResult()
        var inserted: [ChapterRecord] = []
        var matched = Set<Int>()
        for info in incoming {
            var index = indexByID[info.id]
            if index == nil, let number = info.number, let candidates = droppedByNumber[number],
               candidates.count == 1, !matched.contains(candidates[0]) {
                index = candidates[0]
                if manga.lastChapterID == stored[candidates[0]].sourceChapterID { manga.lastChapterID = info.id }
            }
            if let index {
                matched.insert(index)
                var chapter = stored[index]
                chapter.apply(info)
                if chapter != stored[index] {
                    try chapter.update(db)
                    stored[index] = chapter
                }
            } else {
                var chapter = ChapterRecord(mangaID: mangaID, info: info, fetchedAt: date)
                try chapter.insert(db)
                result.added += 1
                inserted.append(chapter)
            }
        }
        result.addedChapterIDs = inserted
            .sorted { ($0.number ?? .infinity) < ($1.number ?? .infinity) }
            .compactMap(\.id)
        if !incoming.isEmpty {
            for (i, chapter) in stored.enumerated() where !matched.contains(i) && !chapter.isRemoved {
                var removed = chapter
                removed.isRemoved = true
                try removed.update(db)
                result.removed += 1
            }
        }
        try manga.update(db)
        // Progress from another device for chapters that were not listed here yet.
        try AppDatabase.applyPendingSync(db, mangaID: mangaID)
        return result
    }
}

extension MangaRecord {
    /// Takes the source's metadata; blank or unknown values keep what is stored.
    mutating func apply(_ detail: MangaDetail) {
        func nonBlank(_ text: String?) -> String? {
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return text
        }
        title = nonBlank(detail.title) ?? title
        coverURL = detail.coverURL ?? coverURL
        url = detail.url ?? url
        author = nonBlank(detail.author) ?? author
        artist = nonBlank(detail.artist) ?? artist
        description = nonBlank(detail.description) ?? description
        if !detail.genres.isEmpty { genres = detail.genres }
        if detail.status != .unknown { status = detail.status }
    }
}

extension ChapterRecord {
    /// Takes the source's fields for a chapter already stored. Read state, progress,
    /// history and a known upload date stay; the id follows the source (see `merge`).
    mutating func apply(_ info: ChapterInfo) {
        sourceChapterID = info.id
        title = info.title
        number = info.number ?? number
        volume = info.volume ?? volume
        scanlator = info.scanlator ?? scanlator
        language = info.language ?? language
        uploadDate = uploadDate ?? info.uploadDate
        url = info.url ?? url
        isRemoved = false
    }
}
