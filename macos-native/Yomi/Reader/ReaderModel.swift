import Foundation
import Observation
import os
import YomiCore

private let readerLog = Logger(subsystem: "com.comiccenter.yomi.mac", category: "reader")

/// One reader window: the title from the database (kept live), the chapter's page list,
/// the decoded pages around the current one, progress saving and the chrome's visibility.
@MainActor @Observable
final class ReaderModel {
    enum Phase: Equatable {
        case loading
        /// Why the chapter could not open; `canRetry` is false when retrying cannot help.
        case failed(String, canRetry: Bool)
        case ready
    }

    enum PageState {
        case loading
        case loaded(PageBitmap)
        case failed(String)
    }

    /// A request to scroll the vertical strip to a page. `serial` makes repeats distinct.
    struct Jump: Equatable {
        let page: Int
        let serial: Int
    }

    let database: AppDatabase
    let mangaID: Int64
    private let requestedChapterID: Int64?
    /// Tells the window which chapter is open, for its route.
    var onChapterChange: (Int64) -> Void = { _ in }

    private(set) var title: TitleDetailPage?
    private(set) var chapter: ChapterRecord?
    private(set) var phase: Phase = .loading
    private(set) var urls: [URL] = []
    /// The URL whose Cloudflare check failed the page list; the failure then offers Verify in Browser.
    private(set) var siteCheckURL: URL?
    /// Pages near the current one; the rest are dropped to bound memory.
    private(set) var pages: [Int: PageState] = [:]
    /// Width over height of every page decoded so far, so the strip keeps its layout
    /// when a page is dropped.
    private(set) var aspects: [Int: CGFloat] = [:]
    /// Each decoded page's original size in pixels, for Original Size.
    private(set) var pixels: [Int: CGSize] = [:]
    /// The window's zoom, kept across pages and chapters.
    private(set) var zoom = ReaderZoom()
    /// Where in the window the last zoom was aimed; nil for the window's centre (menu and keys).
    @ObservationIgnored private(set) var zoomAnchor: CGPoint?
    /// The current page; in spreads the first page of the spread.
    private(set) var page = 0
    private(set) var showsEndPrompt = false
    private(set) var jump: Jump?
    private(set) var chromeVisible = true

    /// Two-page spreads in paged modes; remembered for every title.
    var usesSpreads = UserDefaults.standard.bool(forKey: YomiSettings.spreadsKey) {
        didSet {
            UserDefaults.standard.set(usesSpreads, forKey: YomiSettings.spreadsKey)
            if layout.isPaged { go(to: page) }
        }
    }

    @ObservationIgnored private var lastActivity = Date()
    @ObservationIgnored private var chapterTask: Task<Void, Never>?
    @ObservationIgnored private var pageTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var lastSaved: SavedPoint?
    /// The reader marked a chapter read: on the next chapter change or close, Settings'
    /// "Delete chapters after reading" runs (as Android does after marking a chapter read).
    @ObservationIgnored private var markedRead = false

    private struct SavedPoint: Equatable {
        let chapter: Int64
        let page: Int
        let finished: Bool
    }

    init(database: AppDatabase, route: ReaderRoute) {
        self.database = database
        mangaID = route.mangaID
        requestedChapterID = route.chapterID
    }

    // MARK: Derived

    var mode: MangaRecord.ReadingMode {
        title?.manga.effectiveReadingMode(preferred: YomiSettings.preferredReadingMode) ?? .rightToLeft
    }
    var layout: ReaderLayout { ReaderLayout(pageCount: urls.count, mode: mode, spread: usesSpreads) }
    var progress: Double { phase == .ready ? layout.progress(at: page) : 0 }

    var heading: String {
        [title?.manga.title, chapter?.readerTitle].compactMap(\.self).joined(separator: " · ")
    }

    var nextChapter: ChapterRecord? { neighbour(1) }
    var previousChapter: ChapterRecord? { neighbour(-1) }

    /// Chapters the chapter list offers: those the source lists, plus the open one.
    var chapterChoices: [ChapterRecord] {
        title?.chapters.filter { !$0.isRemoved || $0.id == chapter?.id } ?? []
    }

    var actions: ReaderActions {
        ReaderActions(
            hasNext: nextChapter != nil, hasPrevious: previousChapter != nil,
            next: { [weak self] in self?.openNeighbour(1) },
            previous: { [weak self] in self?.openNeighbour(-1) },
            zoom: zoom,
            setZoom: { [weak self] in self?.setZoom($0) })
    }

    /// Zooms keeping `anchor` (a point in the window) in place; nil keeps the centre.
    func setZoom(_ zoom: ReaderZoom, at anchor: CGPoint? = nil) {
        zoomAnchor = anchor
        self.zoom = zoom
    }

    private func neighbour(_ offset: Int) -> ChapterRecord? {
        guard let id = chapter?.id else { return nil }
        return title?.chapter(offset, from: id)
    }

    // MARK: Title

    /// Follows the title for as long as the window is open: the first value picks the chapter,
    /// later ones bring reading-direction and read-state changes.
    func run() async {
        do {
            for try await value in database.titleDetailPages(mangaID: mangaID) {
                received(value)
            }
        } catch is CancellationError {
            // The window closed.
        } catch {
            readerLog.error("Title \(self.mangaID) observation failed: \(String(describing: error), privacy: .public)")
            if title == nil { phase = .failed("Couldn’t read this title from your library.", canRetry: false) }
        }
    }

    private func received(_ value: TitleDetailPage?) {
        guard let value else {
            readerLog.error("Title \(self.mangaID) is gone")
            title = nil
            cancelLoading()
            phase = .failed("This title is no longer in your library.", canRetry: false)
            return
        }
        let firstValue = title == nil
        let oldMode = mode
        title = value
        if firstValue {
            if let chapter = value.readerChapter(id: requestedChapterID) {
                open(chapter)
            } else {
                phase = .failed("This title has no chapters yet. Refresh it from its page.", canRetry: false)
            }
            return
        }
        if let id = chapter?.id, let fresh = value.chapters.first(where: { $0.id == id }) {
            chapter = fresh
        }
        if mode != oldMode, phase == .ready {
            readerLog.info("Reading direction is now \(self.mode.rawValue, privacy: .public)")
            go(to: page)
        }
    }

    func setReadingMode(_ mode: MangaRecord.ReadingMode) {
        let database = database, mangaID = mangaID
        Task {
            do {
                try await database.setReadingMode(mode, mangaID: mangaID)
            } catch {
                readerLog.error("Saving the reading direction failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: Chapters

    func open(_ chapter: ChapterRecord) {
        guard let id = chapter.id else { return }
        deleteReadDownloads(keeping: id)
        cancelLoading()
        self.chapter = chapter
        urls = []
        aspects = [:]
        page = 0
        showsEndPrompt = false
        siteCheckURL = nil
        phase = .loading
        onChapterChange(id)
        readerLog.info("Opening chapter \(id) (\(chapter.readerTitle, privacy: .public)) of title \(self.mangaID)")
        chapterTask = Task { await loadChapter(chapter) }
    }

    func openNeighbour(_ offset: Int) {
        if let chapter = neighbour(offset) { open(chapter) }
    }

    func retryChapter() {
        if let chapter { open(chapter) }
    }

    /// No downloaded pages and no source to ask.
    private struct MissingSource: Error {}

    /// The downloaded pages when every one is on disk (no network), else the source's page list.
    private func loadChapter(_ chapter: ChapterRecord) async {
        guard let manga = title?.manga else { return }
        let source = OnlineSources.registry[manga.sourceID]
        do {
            let urls = try await ChapterDownloadEngine.files.readerPages(manga: manga, chapter: chapter) {
                guard let source else { throw MissingSource() }
                return try await source.pageURLs(chapterID: chapter.sourceChapterID)
            }
            guard !Task.isCancelled else { return }
            guard !urls.isEmpty else {
                readerLog.error("Chapter \(chapter.id ?? -1) has no pages")
                phase = .failed("The source lists no pages for this chapter.", canRetry: true)
                return
            }
            let origin = urls.first?.isFileURL == true ? "from downloads" : "from the source"
            readerLog.info("Chapter \(chapter.id ?? -1): \(urls.count) pages \(origin, privacy: .public)")
            self.urls = urls
            phase = .ready
            go(to: chapter.readerStartPage(pageCount: urls.count))
        } catch is MissingSource {
            readerLog.error("No source \(manga.sourceID, privacy: .public) for title \(self.mangaID)")
            phase = .failed(
                "This title comes from a source the Mac app doesn’t have, so its pages can’t be loaded.",
                canRetry: false)
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            readerLog.error("Chapter \(chapter.id ?? -1) pages failed: \(String(describing: error), privacy: .public)")
            siteCheckURL = (error as? SiteCheckRequired).flatMap { $0.url ?? source?.baseURL }
            phase = .failed(Self.message(for: error), canRetry: true)
        }
    }

    // MARK: Pages

    /// Shows `index` (the spread holding it), saves progress and loads the pages around it.
    func go(to index: Int) {
        guard phase == .ready, !urls.isEmpty else { return }
        let clamped = min(max(index, 0), urls.count - 1)
        page = layout.isPaged ? layout.spreadStart(clamped) : clamped
        showsEndPrompt = false
        jump = Jump(page: page, serial: (jump?.serial ?? 0) + 1)
        pageChanged(finished: layout.isAtEnd(page))
    }

    func turn(_ direction: ReaderLayout.Direction) {
        guard phase == .ready else { return }
        switch direction {
        case .forward:
            if showsEndPrompt {
                openNeighbour(1)
            } else if let next = layout.next(after: page) {
                go(to: next)
            } else {
                showsEndPrompt = true
            }
        case .backward:
            if showsEndPrompt {
                showsEndPrompt = false
            } else if let previous = layout.previous(before: page) {
                go(to: previous)
            }
        }
    }

    func turn(side: ReaderLayout.ScreenSide) {
        turn(layout.direction(side))
    }

    func dismissEndPrompt() {
        showsEndPrompt = false
    }

    /// The strip scrolled: the first visible page is current; the last page in view finishes the chapter.
    func visiblePagesChanged(_ visible: [Int]) {
        guard phase == .ready, !layout.isPaged, let first = visible.min() else { return }
        page = first
        pageChanged(finished: visible.contains(urls.count - 1))
    }

    /// After Verify in Browser: every page a site check failed loads again.
    func retrySiteCheckPages() {
        for (index, state) in pages {
            if case .failed(SiteCheckRequired.message) = state { retryPage(index) }
        }
    }

    func retryPage(_ index: Int) {
        pageTasks[index]?.cancel()
        pageTasks[index] = nil
        pages[index] = nil
        load(index)
    }

    private func pageChanged(finished: Bool) {
        save(page: finished ? urls.count - 1 : layout.lastVisible(page), finished: finished)
        updatePageWindow()
    }

    /// Loads the pages on screen, then ahead, then behind; drops and cancels the rest.
    private func updatePageWindow() {
        let keep = layout.pagesToKeep(around: page)
        let wanted = Set(keep)
        for (index, task) in pageTasks where !wanted.contains(index) {
            task.cancel()
            pageTasks[index] = nil
        }
        for index in pages.keys where !wanted.contains(index) {
            pages[index] = nil
        }
        for index in keep where pages[index] == nil {
            load(index)
        }
    }

    private func load(_ index: Int) {
        guard urls.indices.contains(index), let manga = title?.manga else { return }
        let url = urls[index]
        let source = OnlineSources.registry[manga.sourceID]
        let box: PageLoader.Box = layout.isPaged ? .page : .strip
        pages[index] = .loading
        pageTasks[index] = Task {
            do {
                let bitmap = try await PageLoader.load(url, source: source, box: box)
                guard !Task.isCancelled else { return }
                pages[index] = .loaded(bitmap)
                aspects[index] = bitmap.aspect
                pixels[index] = bitmap.pixels
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                readerLog.error("Page \(index + 1) failed: \(String(describing: error), privacy: .public)")
                pages[index] = .failed(Self.message(for: error))
            }
            pageTasks[index] = nil
        }
    }

    /// The window closed: stop downloads.
    func close() {
        cancelLoading()
        deleteReadDownloads(keeping: nil)
    }

    /// Once the last save landed, deletes this title's read downloads except `keeping`, the
    /// chapter now open, so its pages are never pulled out from under the reader.
    private func deleteReadDownloads(keeping chapterID: Int64?) {
        guard markedRead else { return }
        markedRead = false
        let saved = saving, mangaID = mangaID
        Task {
            await saved?.value
            ChapterDownloadEngine.deleteReadDownloads(mangaID: mangaID, keeping: chapterID)
        }
    }

    private func cancelLoading() {
        chapterTask?.cancel()
        chapterTask = nil
        for task in pageTasks.values { task.cancel() }
        pageTasks = [:]
        pages = [:]
    }

    // MARK: Progress

    /// Saves in order, off the main actor. Opening a chapter puts it in History; the last page
    /// marks it read.
    private func save(page: Int, finished: Bool) {
        guard let id = chapter?.id else { return }
        let point = SavedPoint(chapter: id, page: page, finished: finished)
        guard point != lastSaved else { return }
        lastSaved = point
        if finished { markedRead = true }
        let previous = saving, database = database, pageCount = urls.count
        saving = Task.detached {
            await previous?.value
            do {
                try database.saveProgress(chapterID: id, page: page, finished: finished, pageCount: pageCount)
            } catch {
                readerLog.error("Saving progress for chapter \(id) failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: Chrome

    /// The mouse moved: show the chrome and restart the idle timer.
    func noteActivity(now: Date = Date()) {
        lastActivity = now
        if !chromeVisible { chromeVisible = true }
    }

    func toggleChrome() {
        chromeVisible.toggle()
        lastActivity = Date()
    }

    /// Hides the chrome after the Settings delay (2.5 s by default) without mouse movement,
    /// unless the pointer rests on it, there is nothing to read yet, or the delay is Never (0).
    /// Returns true when it hid.
    func hideChromeIfIdle(pointerOnChrome: Bool, now: Date = Date()) -> Bool {
        let delay = YomiSettings.chromeHideDelay
        guard chromeVisible, !pointerOnChrome, phase == .ready, !showsEndPrompt, delay > 0,
              now.timeIntervalSince(lastActivity) >= delay
        else { return false }
        chromeVisible = false
        return true
    }

    // MARK: Messages

    static func message(for error: any Error) -> String {
        if let error = error as? LocalizedError, let description = error.errorDescription { return description }
        return error.localizedDescription
    }
}
