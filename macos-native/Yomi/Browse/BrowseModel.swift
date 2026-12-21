import Foundation
import Observation
import os
import YomiCore

/// Browse's state: the feed of the selected source and listing, each source's genres, and
/// which of the source's titles are in the library. Paging rules live in `BrowseFeed`.
@MainActor @Observable
final class BrowseModel {
    static let log = Logger(subsystem: "com.comiccenter.yomi.mac", category: "browse")

    let database: AppDatabase
    private(set) var feed: BrowseFeed
    /// Genres per source id; a source without genres (or whose list failed) maps to [].
    private(set) var genres: [String: [GenreOption]] = [:]
    /// Source manga ids of the selected source's titles that are in the library.
    private(set) var libraryIDs: Set<String> = []
    /// The result being saved before its title screen opens.
    private(set) var openingID: String?
    /// Why the last open failed.
    var openError: String?
    /// The URL whose Cloudflare check failed the last page; the failure then offers Verify in Browser.
    private(set) var siteCheckURL: URL?

    init(database: AppDatabase, sourceID: String) {
        self.database = database
        feed = BrowseFeed(sourceID: sourceID, listing: .popular)
    }

    /// Switches to a listing, then loads its first page unless it already has results.
    /// Called from a `.task`, so leaving the screen cancels the request; it is asked again on return.
    func show(sourceID: String, listing: BrowseListing) async {
        if feed.sourceID != sourceID || feed.listing != listing {
            Self.log.info("Show \(sourceID, privacy: .public) \(String(describing: listing), privacy: .public)")
            feed = BrowseFeed(sourceID: sourceID, listing: listing)
        }
        guard feed.items.isEmpty, let request = feed.next() else { return }
        await load(request)
    }

    /// The next page, when the end of the grid comes into view. Not tied to a view's
    /// lifetime, so scrolling the trigger away does not cancel it.
    func loadMore() {
        guard let request = feed.next() else { return }
        Task { await load(request) }
    }

    func retry() {
        guard let request = feed.retry() else { return }
        Task { await load(request) }
    }

    /// Whether `id` is among the last results, whose appearance asks for the next page.
    func isNearEnd(_ id: String) -> Bool {
        feed.items.suffix(8).contains { $0.id == id }
    }

    private func load(_ request: BrowseRequest) async {
        guard let source = OnlineSources.registry[request.sourceID] else {
            siteCheckURL = nil
            feed.fail(SourceError.unsupported("This source is not available."), for: request)
            return
        }
        do {
            let page = try await source.page(of: request.listing, page: request.page)
            Self.log.debug("\(request.sourceID, privacy: .public) page \(request.page): \(page.items.count) titles, more: \(page.hasNextPage)")
            feed.receive(page, for: request)
        } catch let error where BrowseFeed.isCancellation(error) {
            feed.cancel(request)
        } catch {
            Self.log.error("\(request.sourceID, privacy: .public) page \(request.page) failed: \(String(describing: error), privacy: .public)")
            siteCheckURL = (error as? SiteCheckRequired).map { $0.url ?? source.baseURL }
            feed.fail(error, for: request)
        }
    }

    // MARK: Genres and library marks

    /// Loads a source's genres once. Genres are optional, so a failure only hides the menu.
    func loadGenres(sourceID: String) async {
        guard genres[sourceID] == nil, let source = OnlineSources.registry[sourceID] else { return }
        do {
            genres[sourceID] = try await source.genres()
        } catch let error where BrowseFeed.isCancellation(error) {
            return
        } catch {
            Self.log.error("\(sourceID, privacy: .public) genres failed: \(String(describing: error), privacy: .public)")
            genres[sourceID] = []
        }
    }

    /// Follows which of the source's titles are in the library until cancelled.
    func observeLibrary(sourceID: String) async {
        libraryIDs = []
        do {
            for try await ids in database.libraryMangaIDs(sourceID: sourceID) {
                libraryIDs = ids
            }
        } catch {
            if !(error is CancellationError) {
                Self.log.error("Library marks failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: Opening a result

    /// Saves the result as a title row (outside the library unless it is already there) and
    /// returns its route; the title screen then refreshes it from the source.
    func open(_ summary: MangaSummary) async -> TitleRoute? {
        guard openingID == nil else { return nil }
        openingID = summary.id
        defer { openingID = nil }
        do {
            let id = try await database.browsedTitleID(sourceID: feed.sourceID, summary: summary)
            Self.log.info("Open \(self.feed.sourceID, privacy: .public)/\(summary.id, privacy: .public) as title \(id)")
            return TitleRoute(id: id, title: summary.title)
        } catch {
            Self.log.error("Open failed: \(String(describing: error), privacy: .public)")
            openError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return nil
        }
    }
}
