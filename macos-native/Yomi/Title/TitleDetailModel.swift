import Foundation
import Observation
import os
import YomiCore

/// The title screen's state: the page from the database, kept live by a GRDB observation,
/// and the background refresh from the source.
@MainActor @Observable
final class TitleDetailModel {
    let database: AppDatabase
    let mangaID: Int64

    /// Nil until the first read, which is immediate.
    private(set) var page: TitleDetailPage?
    /// The row is gone (deleted by an import while the screen was open).
    private(set) var isMissing = false
    private(set) var isRefreshing = false
    /// Why the last refresh failed; shown in a banner with Retry.
    private(set) var refreshError: String?
    private var didAutoRefresh = false
    private static let log = Logger(subsystem: "com.comiccenter.yomi.mac", category: "title")

    init(database: AppDatabase, mangaID: Int64) {
        self.database = database
        self.mangaID = mangaID
    }

    /// Titles from sources the Mac does not have (old Tachiyomi sources) cannot be refreshed.
    var canRefresh: Bool {
        page.map { SourceRegistry.app[$0.manga.sourceID] != nil } ?? false
    }

    /// Follows the database for as long as the screen is shown; refreshes once from the
    /// source after the first page is on screen.
    func observe() async {
        Self.log.debug("Observing title \(self.mangaID)")
        do {
            for try await page in database.titleDetailPages(mangaID: mangaID) {
                if self.page == nil {
                    Self.log.debug("Title \(self.mangaID): first page, \(page?.chapters.count ?? -1) chapters")
                }
                self.page = page
                isMissing = page == nil
                if !didAutoRefresh, canRefresh {
                    didAutoRefresh = true
                    refresh()
                }
            }
        } catch is CancellationError {
            // The screen went away.
        } catch {
            // A read error leaves the last page in place.
            Self.log.error("Title \(self.mangaID) observation failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Fetches the detail and chapters; the observation redraws the screen when they land.
    func refresh() {
        guard canRefresh, !isRefreshing else { return }
        isRefreshing = true
        refreshError = nil
        let database = database, mangaID = mangaID
        Task {
            do {
                try await database.refreshTitle(mangaID: mangaID, sources: OnlineSources.registry)
            } catch {
                refreshError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            isRefreshing = false
        }
    }

    // MARK: Library and categories (the observation shows each change)

    func addToLibrary() async {
        try? await database.addToLibrary(mangaID: mangaID)
    }

    func removeFromLibrary() async {
        try? await database.removeFromLibrary(mangaID: mangaID)
    }

    func setCategory(_ categoryID: Int64, contains: Bool) {
        let database = database, mangaID = mangaID
        Task { try? await database.setCategory(categoryID, contains: contains, mangaID: mangaID) }
    }

    func addToNewCategory(named name: String) {
        let database = database, mangaID = mangaID
        Task { try? await database.addToNewCategory(named: name, mangaID: mangaID) }
    }

    func setReadingMode(_ mode: MangaRecord.ReadingMode) {
        let database = database, mangaID = mangaID
        Task { try? await database.setReadingMode(mode, mangaID: mangaID) }
    }

    // MARK: Chapters (keyed by sourceChapterID, the list's selection)

    func setRead(_ isRead: Bool, chapters keys: Set<String>) {
        let ids = page?.chapters.filter { keys.contains($0.sourceChapterID) }.compactMap(\.id) ?? []
        let database = database
        Task { try? await database.setRead(isRead, chapterIDs: ids) }
    }

    func markPreviousRead(before key: String) {
        guard let id = chapter(key)?.id else { return }
        let database = database
        Task { try? await database.markPreviousRead(chapterID: id) }
    }

    func chapter(_ key: String) -> ChapterRecord? {
        page?.chapters.first { $0.sourceChapterID == key }
    }
}
