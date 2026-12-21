import Foundation

/// One device's reading state in Google Drive, `Yomi Sync/yomi-sync-<deviceId>.json`
/// (docs/sync-format.md, v1, shared with the Android app). Every key may be missing and
/// unknown keys are ignored. Times are milliseconds since 1970 (UTC).
public struct SyncFile: Codable, Sendable, Equatable {
    public static let version = 1

    public var v: Int?
    public var deviceId: String?
    public var platform: String?
    public var writtenAt: Int64?
    public var categories: [SyncCategory]?
    public var manga: [SyncManga]?
}

/// An entry of the category list, keyed by name.
public struct SyncCategory: Codable, Sendable, Equatable {
    public var name: String?
    public var exists: Bool?
    public var order: Int?
    public var at: Int64?
}

/// A title: identity, metadata for creating it, and the library and categories groups.
public struct SyncManga: Codable, Sendable, Equatable {
    public var sourceKey: String?
    public var sourceMangaId: String?
    public var title: String?
    public var coverUrl: String?
    public var sourceUrl: String?
    public var author: String?
    public var artist: String?
    public var inLibrary: Bool?
    public var libraryAt: Int64?
    public var categories: [String]?
    public var categoriesAt: Int64?
    public var chapters: [SyncChapter]?
}

/// A chapter, by `sourceChapterId` within its title: the read and page groups.
public struct SyncChapter: Codable, Sendable, Equatable {
    public var sourceChapterId: String?
    public var number: Double?
    public var title: String?
    public var isRead: Bool?
    public var readAt: Int64?
    public var lastPageRead: Int?
    public var pageAt: Int64?
}

/// Milliseconds since 1970, the file's time unit.
enum SyncTime {
    static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
}

// MARK: - Merge rule

/// Per group the later time wins; on a tie `true` beats `false`, the larger page wins, and the
/// larger sorted category list (as JSON text) wins. A group without its value carries no
/// information; a value without its time counts as time 0. Every tie-break is a strict order,
/// so merging is order-independent, and merging the same data again changes nothing.
enum SyncMerge {
    static func pick<Value>(
        _ a: Value?, _ aAt: Int64?, _ b: Value?, _ bAt: Int64?, bWinsTie: (Value, Value) -> Bool
    ) -> (value: Value, at: Int64)? {
        guard let a else { return b.map { (value: $0, at: bAt ?? 0) } }
        guard let b else { return (value: a, at: aAt ?? 0) }
        let (ta, tb) = (aAt ?? 0, bAt ?? 0)
        return tb > ta || (tb == ta && bWinsTie(a, b)) ? (value: b, at: tb) : (value: a, at: ta)
    }

    static func trueWins(_ a: Bool, _ b: Bool) -> Bool { b && !a }
    static func largerWins(_ a: Int, _ b: Int) -> Bool { b > a }

    /// Compares the JSON arrays of the sorted names by UTF-16 code units, as Dart's
    /// `jsonEncode(list..sort())` and `String.compareTo` do.
    static func largerListWins(_ a: [String], _ b: [String]) -> Bool {
        listJSON(a).utf16.lexicographicallyPrecedes(listJSON(b).utf16)
    }

    static func sorted(_ names: [String]) -> [String] {
        names.sorted { (x: String, y: String) -> Bool in x.utf16.lexicographicallyPrecedes(y.utf16) }
    }

    static func listJSON(_ names: [String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let data = (try? encoder.encode(sorted(names))) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Category entries tie on `exists` (true wins), then on the larger order.
    static func categoryWins(_ a: SyncCategory, _ b: SyncCategory) -> Bool {
        let (ea, eb) = (a.exists ?? false, b.exists ?? false)
        return ea != eb ? eb : (b.order ?? 0) > (a.order ?? 0)
    }

    /// The category lists merged by name, in first-seen order.
    static func categories(_ lists: [[SyncCategory]]) -> [SyncCategory] {
        var order: [String] = []
        var byName: [String: SyncCategory] = [:]
        for entry in lists.joined() {
            guard let name = entry.name, !name.isEmpty, entry.exists != nil else { continue }
            guard let current = byName[name] else {
                order.append(name)
                byName[name] = SyncCategory(name: name, exists: entry.exists, order: entry.order, at: entry.at ?? 0)
                continue
            }
            let winner = pick(current, current.at, entry, entry.at, bWinsTie: categoryWins)
            if var value = winner?.value {
                value.at = winner?.at
                byName[name] = value
            }
        }
        return order.compactMap { byName[$0] }
    }
}

extension SyncManga {
    /// The groups merged with another view of the same title. Metadata keeps this side's
    /// values and fills gaps from the other; chapters are merged by id.
    func merged(with other: SyncManga) -> SyncManga {
        var result = self
        result.sourceKey = sourceKey ?? other.sourceKey
        result.sourceMangaId = sourceMangaId ?? other.sourceMangaId
        result.title = title ?? other.title
        result.coverUrl = coverUrl ?? other.coverUrl
        result.sourceUrl = sourceUrl ?? other.sourceUrl
        result.author = author ?? other.author
        result.artist = artist ?? other.artist
        let library = SyncMerge.pick(inLibrary, libraryAt, other.inLibrary, other.libraryAt, bWinsTie: SyncMerge.trueWins)
        result.inLibrary = library?.value
        result.libraryAt = library?.at
        let categories = SyncMerge.pick(
            categories, categoriesAt, other.categories, other.categoriesAt, bWinsTie: SyncMerge.largerListWins)
        result.categories = categories?.value
        result.categoriesAt = categories?.at
        if chapters != nil || other.chapters != nil {
            result.chapters = SyncChapter.merged(chapters ?? [], other.chapters ?? [])
        }
        return result
    }
}

extension SyncChapter {
    /// The read and page groups merged with another view of the same chapter.
    func merged(with other: SyncChapter) -> SyncChapter {
        var result = self
        result.sourceChapterId = sourceChapterId ?? other.sourceChapterId
        result.number = number ?? other.number
        result.title = title ?? other.title
        let read = SyncMerge.pick(isRead, readAt, other.isRead, other.readAt, bWinsTie: SyncMerge.trueWins)
        result.isRead = read?.value
        result.readAt = read?.at
        let page = SyncMerge.pick(lastPageRead, pageAt, other.lastPageRead, other.pageAt, bWinsTie: SyncMerge.largerWins)
        result.lastPageRead = page?.value
        result.pageAt = page?.at
        return result
    }

    /// Two chapter lists merged by id, in first-seen order; chapters without an id are dropped.
    static func merged(_ a: [SyncChapter], _ b: [SyncChapter]) -> [SyncChapter] {
        var order: [String] = []
        var byID: [String: SyncChapter] = [:]
        for chapter in a + b {
            guard let id = chapter.sourceChapterId, !id.isEmpty else { continue }
            if let current = byID[id] {
                byID[id] = current.merged(with: chapter)
            } else {
                order.append(id)
                byID[id] = chapter
            }
        }
        return order.compactMap { byID[$0] }
    }

    /// True when the other side's read group differs from this one's.
    func readDiffers(from other: SyncChapter) -> Bool {
        isRead != other.isRead || (readAt ?? 0) != (other.readAt ?? 0)
    }

    func pageDiffers(from other: SyncChapter) -> Bool {
        lastPageRead != other.lastPageRead || (pageAt ?? 0) != (other.pageAt ?? 0)
    }
}
