import Foundation
import GRDB

extension MangaStatus: DatabaseValueConvertible {}
extension MangaRecord.ReadingMode: DatabaseValueConvertible {}

/// A title the app knows about: in the library, or opened once and cached.
public struct MangaRecord: Codable, Sendable, Hashable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "manga"
    public static let chapters = hasMany(ChapterRecord.self)
    public static let mangaCategories = hasMany(MangaCategoryRecord.self)
    public static let categories = hasMany(
        CategoryRecord.self, through: mangaCategories, using: MangaCategoryRecord.category)

    public var id: Int64?
    /// `"{sourceID}::{sourceMangaID}"`, the identity used across devices and in backups.
    public var sourceKey: String
    public var sourceID: String
    public var sourceMangaID: String
    public var title: String
    public var coverURL: URL?
    public var url: URL?
    public var author: String?
    public var artist: String?
    public var description: String?
    public var genres: [String]
    public var status: MangaStatus
    public var inLibrary: Bool
    public var dateAdded: Date?
    public var updatedAt: Date?
    /// Resume point: the chapter, its number and page last read, and when.
    public var lastChapterID: String?
    public var lastChapterNumber: Double?
    public var lastPage: Int
    public var lastReadAt: Date?
    /// The direction chosen on the title screen (schema v2); nil follows `defaultReadingMode`.
    public var readingMode: ReadingMode?

    /// How the reader lays out pages. Nested so the name cannot clash with a system type.
    public enum ReadingMode: String, Codable, Sendable, CaseIterable {
        case leftToRight, rightToLeft, vertical
    }

    public init(
        id: Int64? = nil, sourceID: String, sourceMangaID: String, title: String,
        coverURL: URL? = nil, url: URL? = nil, author: String? = nil, artist: String? = nil,
        description: String? = nil, genres: [String] = [], status: MangaStatus = .unknown,
        inLibrary: Bool = false, dateAdded: Date? = nil, updatedAt: Date? = nil,
        lastChapterID: String? = nil, lastChapterNumber: Double? = nil, lastPage: Int = 0,
        lastReadAt: Date? = nil, readingMode: ReadingMode? = nil
    ) {
        self.id = id
        self.sourceKey = Self.sourceKey(sourceID: sourceID, mangaID: sourceMangaID)
        self.sourceID = sourceID
        self.sourceMangaID = sourceMangaID
        self.title = title
        self.coverURL = coverURL
        self.url = url
        self.author = author
        self.artist = artist
        self.description = description
        self.genres = genres
        self.status = status
        self.inLibrary = inLibrary
        self.dateAdded = dateAdded
        self.updatedAt = updatedAt
        self.lastChapterID = lastChapterID
        self.lastChapterNumber = lastChapterNumber
        self.lastPage = lastPage
        self.lastReadAt = lastReadAt
        self.readingMode = readingMode
    }

    public static func sourceKey(sourceID: String, mangaID: String) -> String {
        "\(sourceID)::\(mangaID)"
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public struct ChapterRecord: Codable, Sendable, Hashable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "chapter"
    public static let manga = belongsTo(MangaRecord.self)

    public var id: Int64?
    public var mangaID: Int64
    /// The source's chapter id (`ChapterInfo.id`); unique per title.
    public var sourceChapterID: String
    public var title: String
    public var number: Double?
    public var volume: Double?
    public var scanlator: String?
    public var language: String?
    public var uploadDate: Date?
    public var url: URL?
    public var isRead: Bool
    public var lastPageRead: Int
    public var pageCount: Int
    /// When the chapter was last opened; the History screen lists chapters by this.
    public var readAt: Date?
    /// When the row was first fetched from the source; drives Updates.
    public var dateFetched: Date?
    /// The source no longer lists this chapter (schema v2). Kept for its read state.
    public var isRemoved: Bool

    public init(
        id: Int64? = nil, mangaID: Int64, sourceChapterID: String, title: String,
        number: Double? = nil, volume: Double? = nil, scanlator: String? = nil,
        language: String? = nil, uploadDate: Date? = nil, url: URL? = nil,
        isRead: Bool = false, lastPageRead: Int = 0, pageCount: Int = 0,
        readAt: Date? = nil, dateFetched: Date? = nil, isRemoved: Bool = false
    ) {
        self.id = id
        self.mangaID = mangaID
        self.sourceChapterID = sourceChapterID
        self.title = title
        self.number = number
        self.volume = volume
        self.scanlator = scanlator
        self.language = language
        self.uploadDate = uploadDate
        self.url = url
        self.isRead = isRead
        self.lastPageRead = lastPageRead
        self.pageCount = pageCount
        self.readAt = readAt
        self.dateFetched = dateFetched
        self.isRemoved = isRemoved
    }

    public init(mangaID: Int64, info: ChapterInfo, fetchedAt: Date = Date()) {
        self.init(
            mangaID: mangaID, sourceChapterID: info.id, title: info.title, number: info.number,
            volume: info.volume, scanlator: info.scanlator, language: info.language,
            uploadDate: info.uploadDate, url: info.url, dateFetched: fetchedAt)
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

public struct CategoryRecord: Codable, Sendable, Hashable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "category"

    public var id: Int64?
    public var name: String
    public var sortOrder: Int

    public init(id: Int64? = nil, name: String, sortOrder: Int) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// Library membership of a title in a category.
public struct MangaCategoryRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "manga_category"
    public static let category = belongsTo(CategoryRecord.self)

    public var mangaID: Int64
    public var categoryID: Int64

    public init(mangaID: Int64, categoryID: Int64) {
        self.mangaID = mangaID
        self.categoryID = categoryID
    }
}

/// One stored source preference; `value` is JSON (a bool, string or string list).
public struct SourceSettingRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "source_setting"

    public var sourceID: String
    public var key: String
    public var value: String

    public init(sourceID: String, key: String, value: String) {
        self.sourceID = sourceID
        self.key = key
        self.value = value
    }
}
