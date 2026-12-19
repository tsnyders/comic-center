import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The contract every source implements. Ids match the Android app's, so
/// backups and library keys carry over.
public protocol MangaSource: Sendable {
    /// Stable id, e.g. "mangadex_en_v5".
    var id: String { get }
    var name: String { get }
    var baseURL: URL { get }
    /// BCP-47 tag, e.g. "en".
    var language: String { get }
    /// Headers every page and cover image request must carry.
    var imageHeaders: [String: String] { get }
    /// Page discovery needs the in-app browser (`BrowserFetching`).
    var needsBrowserForPages: Bool { get }
    /// An 18+ source (Android's `isNsfw`): Browse hides it unless "Show 18+ sources" is on.
    var isNSFW: Bool { get }
    var preferences: [SourcePreference] { get }

    func filters() async -> [SourceFilter]
    func popular(page: Int) async throws -> Page<MangaSummary>
    func latest(page: Int) async throws -> Page<MangaSummary>
    func search(_ query: String, page: Int, filters: [SourceFilter]) async throws -> Page<MangaSummary>
    /// Genres with a browse route; empty when the source has none.
    func genres() async throws -> [GenreOption]
    func byGenre(_ genre: GenreOption, page: Int) async throws -> Page<MangaSummary>
    func detail(mangaID: String) async throws -> MangaDetail
    func chapters(mangaID: String) async throws -> [ChapterInfo]
    /// Ordered full-resolution page image URLs.
    func pageURLs(chapterID: String) async throws -> [URL]
}

extension MangaSource {
    public var needsBrowserForPages: Bool { false }
    public var isNSFW: Bool { false }
    public var preferences: [SourcePreference] { [] }
    public func filters() async -> [SourceFilter] { [] }
    public func genres() async throws -> [GenreOption] { [] }
    public func byGenre(_ genre: GenreOption, page: Int) async throws -> Page<MangaSummary> {
        throw SourceError.unsupported("Genre browsing is unavailable for \(name).")
    }

    /// A request for a page or cover image with this source's headers.
    public func imageRequest(for url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        for (name, value) in imageHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }
}

public enum SourceError: Error, Equatable, LocalizedError {
    case unsupported(String)
    /// The response did not have the shape the source expects.
    case invalidResponse(String)
    case invalidID(String)
    case noPages(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let m), .invalidResponse(let m), .invalidID(let m), .noPages(let m): m
        }
    }
}

/// The sources the app offers, by id.
public struct SourceRegistry: Sendable {
    public let all: [any MangaSource]

    public init(_ sources: [any MangaSource]) {
        var seen = Set<String>()
        all = sources.filter { seen.insert($0.id).inserted }
    }

    public subscript(id: String) -> (any MangaSource)? {
        all.first { $0.id == id }
    }

    /// The sources Browse offers: 18+ ones only when shown. Lookups by id (library, reader,
    /// updates, downloads) still find every source.
    public func browsable(showingNSFW: Bool) -> [any MangaSource] {
        showingNSFW ? all : all.filter { !$0.isNSFW }
    }
}
