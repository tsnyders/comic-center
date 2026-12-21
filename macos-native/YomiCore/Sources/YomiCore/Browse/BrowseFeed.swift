import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What the Browse screen lists from a source.
public enum BrowseListing: Sendable, Hashable {
    case popular
    case latest
    case genre(GenreOption)
    /// A search of the source's titles, without filters.
    case search(String)
}

extension MangaSource {
    /// One page of a Browse listing; pages count from 1.
    public func page(of listing: BrowseListing, page: Int) async throws -> Page<MangaSummary> {
        switch listing {
        case .popular: try await popular(page: page)
        case .latest: try await latest(page: page)
        case .genre(let genre): try await byGenre(genre, page: page)
        case .search(let query): try await search(query, page: page, filters: [])
        }
    }
}

/// A page the feed asked for. A result is only taken while it is the request in flight,
/// so a late answer for an older listing or page is dropped.
public struct BrowseRequest: Sendable, Hashable {
    public let sourceID: String
    public let listing: BrowseListing
    public let page: Int
}

/// The titles of one listing loaded so far, a page at a time, without repeats.
///
/// `next()` hands out one request at a time; its answer goes to `receive`, `fail` or
/// `cancel`. A page that adds no new title ends the feed, so a source that repeats its
/// last page (or always says there is more) cannot loop forever.
public struct BrowseFeed: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        /// More pages may follow; nothing is loading.
        case idle
        case loading
        /// The last request failed; `retry()` asks again for the same page.
        case failed(String)
        /// The source has no more pages.
        case finished
    }

    public let sourceID: String
    public let listing: BrowseListing
    public private(set) var items: [MangaSummary] = []
    public private(set) var phase: Phase = .idle
    private var nextPage = 1
    private var inFlight: BrowseRequest?
    private var seen = Set<String>()

    public init(sourceID: String, listing: BrowseListing) {
        self.sourceID = sourceID
        self.listing = listing
    }

    /// The next page to fetch, or nil while one is loading, after a failure and at the end.
    public mutating func next() -> BrowseRequest? {
        guard phase == .idle else { return nil }
        let request = BrowseRequest(sourceID: sourceID, listing: listing, page: nextPage)
        inFlight = request
        phase = .loading
        return request
    }

    /// Asks again for the page that failed.
    public mutating func retry() -> BrowseRequest? {
        guard case .failed = phase else { return nil }
        phase = .idle
        return next()
    }

    /// Adds a fetched page, dropping titles already listed.
    public mutating func receive(_ page: Page<MangaSummary>, for request: BrowseRequest) {
        guard request == inFlight else { return }
        inFlight = nil
        let fresh = page.items.filter { seen.insert($0.id).inserted }
        items += fresh
        nextPage = request.page + 1
        phase = page.hasNextPage && !fresh.isEmpty ? .idle : .finished
    }

    public mutating func fail(_ error: any Error, for request: BrowseRequest) {
        guard request == inFlight else { return }
        inFlight = nil
        phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    }

    /// The request was cancelled (the screen went away); the same page can be asked for again.
    public mutating func cancel(_ request: BrowseRequest) {
        guard request == inFlight else { return }
        inFlight = nil
        phase = .idle
    }

    /// True when `error` means the request was cancelled rather than failed.
    public static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}
