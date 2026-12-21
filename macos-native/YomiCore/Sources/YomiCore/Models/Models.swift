import Foundation

/// A title in a source listing or search result.
public struct MangaSummary: Codable, Sendable, Hashable {
    public var id: String
    public var title: String
    public var coverURL: URL?
    public var url: URL?

    public init(id: String, title: String, coverURL: URL? = nil, url: URL? = nil) {
        self.id = id
        self.title = title
        self.coverURL = coverURL
        self.url = url
    }
}

public enum MangaStatus: String, Codable, Sendable, CaseIterable {
    case ongoing, completed, hiatus, cancelled, unknown

    /// Maps the many spellings sources and backups use onto the five states.
    public init(loose value: String?) {
        switch value?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "ongoing", "releasing", "publishing": self = .ongoing
        case "completed", "finished": self = .completed
        case "hiatus": self = .hiatus
        case "cancelled", "canceled", "dropped": self = .cancelled
        default: self = .unknown
        }
    }
}

/// Full metadata shown when a title is opened.
public struct MangaDetail: Codable, Sendable, Hashable {
    public var id: String
    public var title: String
    public var coverURL: URL?
    public var url: URL?
    public var author: String?
    public var artist: String?
    public var description: String?
    public var genres: [String]
    public var status: MangaStatus

    public init(
        id: String, title: String, coverURL: URL? = nil, url: URL? = nil,
        author: String? = nil, artist: String? = nil, description: String? = nil,
        genres: [String] = [], status: MangaStatus = .unknown
    ) {
        self.id = id
        self.title = title
        self.coverURL = coverURL
        self.url = url
        self.author = author
        self.artist = artist
        self.description = description
        self.genres = genres
        self.status = status
    }
}

public struct ChapterInfo: Codable, Sendable, Hashable {
    /// Source-native chapter id; stored as `chapter.sourceChapterID`.
    public var id: String
    public var title: String
    public var number: Double?
    public var volume: Double?
    public var scanlator: String?
    public var language: String?
    public var uploadDate: Date?
    public var url: URL?

    public init(
        id: String, title: String, number: Double? = nil, volume: Double? = nil,
        scanlator: String? = nil, language: String? = nil, uploadDate: Date? = nil, url: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.number = number
        self.volume = volume
        self.scanlator = scanlator
        self.language = language
        self.uploadDate = uploadDate
        self.url = url
    }
}

/// A genre a source can browse; `id` belongs to the source.
public struct GenreOption: Codable, Sendable, Hashable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// One page of a listing.
public struct Page<Item: Sendable>: Sendable {
    public var items: [Item]
    public var hasNextPage: Bool

    public init(items: [Item], hasNextPage: Bool) {
        self.items = items
        self.hasNextPage = hasNextPage
    }
}

extension Page: Equatable where Item: Equatable {}
