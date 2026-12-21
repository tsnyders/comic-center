import os
import SwiftUI
import YomiCore

private let libraryLog = Logger(subsystem: "com.comiccenter.yomi.mac", category: "library")

/// Grid of cover cards or a list; the toolbar switch is remembered.
enum LibraryLayout: String {
    case grid, list
}

/// The Library section (GlassMacLibrary): category chips over a grid or list of the titles.
/// The page follows the database live through a GRDB observation, so an import shows at once.
struct LibraryView: View {
    let database: AppDatabase
    /// The toolbar search text; titles containing it are shown.
    var search = ""
    /// Pushes a title's page.
    let onOpen: (TitleRoute) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    @AppStorage("libraryLayout") private var layout: LibraryLayout = .grid
    /// The selected chip: a category id, or 0 for All.
    @AppStorage("libraryCategory") private var categoryID = 0
    @AppStorage("librarySort") private var sort: LibrarySort = .title
    @AppStorage("libraryUnreadOnly") private var unreadOnly = false
    @AppStorage("libraryDownloadedOnly") private var downloadedOnly = false
    /// Titles with a finished download, for the cover badges: one query for the whole library.
    @State private var downloadedIDs: Set<Int64> = []
    /// Nil until the first read finishes, so an empty library does not flash its empty state.
    @State private var page: LibraryPage?
    /// Grid columns for the current width; also the step for ↑ and ↓.
    @State private var columnCount = 6
    /// The card with keyboard focus; Return opens it and the arrow keys move it.
    @FocusState private var focusedID: Int64?
    /// The title waiting for the Remove confirmation.
    @State private var pendingRemoval: LibraryEntry?
    /// A Mark All as Read or Remove that failed, shown in an alert.
    @State private var actionError: String?

    private static let cardMinWidth: CGFloat = 128
    private static let gridSpacing: CGFloat = 18

    private var query: LibraryQuery {
        LibraryQuery(
            categoryID: categoryID == 0 ? nil : Int64(categoryID), sort: sort, unreadOnly: unreadOnly,
            downloadedOnly: downloadedOnly, search: search)
    }

    var body: some View {
        ScrollViewReader { proxy in
            content(proxy)
        }
        .confirmationDialog(
            "Remove \(pendingRemoval?.title ?? "this title") from your library?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            presenting: pendingRemoval
        ) { item in
            if downloadedIDs.contains(item.id) {
                Button("Remove and Delete Downloads", role: .destructive) { remove(item, deletingDownloads: true) }
                Button("Remove, Keep Downloads") { remove(item, deletingDownloads: false) }
            } else {
                Button("Remove", role: .destructive) { remove(item, deletingDownloads: false) }
            }
        } message: { item in
            Text(downloadedIDs.contains(item.id)
                ? "Its chapters and reading progress are kept. Its downloads can go too."
                : "Its chapters and reading progress are kept.")
        }
        .alert("Something went wrong", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK") {}
        } message: {
            Text(actionError ?? "")
        }
    }

    private func content(_ proxy: ScrollViewProxy) -> some View {
        ScrollView {
            if let page {
                VStack(alignment: .leading, spacing: 0) {
                    if showsContinueReading, !page.continueReading.isEmpty {
                        continueReading(page.continueReading)
                    }
                    header(page.categories)
                    if page.items.isEmpty {
                        emptyState(page)
                    } else if layout == .grid {
                        grid(page.items)
                    } else {
                        list(page.items)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .onKeyPress(.return) {
                    guard let item = page.items.first(where: { $0.id == focusedID }) else { return .ignored }
                    open(item)
                    return .handled
                }
                .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow]) { press in
                    moveFocus(press.key, in: page.items, proxy: proxy)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            let content = width - 48
            columnCount = max(1, Int((content + Self.gridSpacing) / (Self.cardMinWidth + Self.gridSpacing)))
        }
        .background(YomiTheme.Palette.canvas.color)
        // A new query (chip, sort, filter, search) restarts the observation; the old page
        // stays on screen until the new one arrives.
        .task(id: query) {
            do {
                for try await page in database.libraryPages(query) {
                    self.page = page
                }
            } catch {
                // Cancelled by the next query; a read error leaves the last page in place.
            }
        }
        // Separate from the page, so download progress never refetches the library.
        .task {
            do {
                for try await ids in database.downloadedMangaIDs() { downloadedIDs = ids }
            } catch {
                // Cancelled with the view; a read error keeps the last badges.
            }
        }
        .onChange(of: page?.categories) { _, categories in
            // The selected category was deleted (e.g. by an import): back to All.
            if let categories, categoryID != 0, !categories.contains(where: { $0.id == Int64(categoryID) }) {
                categoryID = 0
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Sort By", selection: $sort) {
                        ForEach(LibrarySort.allCases, id: \.self) { sort in
                            Text(sort.menuTitle).tag(sort)
                        }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Toggle("Unread Only", isOn: $unreadOnly)
                    Toggle("Downloaded Only", isOn: $downloadedOnly)
                } label: {
                    Label("Sort and Filter", image: YomiIcon.filter.rawValue)
                }
                .help("Sort and Filter")
            }
            ToolbarItem(placement: .primaryAction) {
                Picker("Layout", selection: $layout) {
                    Label("Grid", image: YomiIcon.grid.rawValue).tag(LibraryLayout.grid)
                    Label("List", image: YomiIcon.list.rawValue).tag(LibraryLayout.list)
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .help("Show as Grid or List")
            }
        }
    }

    /// The continue strip belongs to the whole library: only on All, and not while searching.
    private var showsContinueReading: Bool {
        query.categoryID == nil && search.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: Actions

    private func open(_ item: LibraryEntry) {
        onOpen(TitleRoute(id: item.id, title: item.title))
    }

    /// Resume opens the reader at the title's Continue chapter. Naming the chapter brings an
    /// open reader on it forward; without one the reader works it out itself.
    private func resume(_ item: LibraryEntry) {
        let chapterID = (try? database.titleDetailPage(mangaID: item.id))?.resume?.chapter.id
        openWindow(id: "reader", value: ReaderRoute(mangaID: item.id, chapterID: chapterID))
    }

    /// The live observation redraws the card once the write lands; a failed write leaves it as
    /// it was and says so.
    private func markAllRead(_ item: LibraryEntry) {
        Task {
            do {
                try await database.markAllRead(mangaID: item.id)
            } catch {
                report(error, "Couldn’t mark \(item.title) as read")
            }
        }
    }

    private func remove(_ item: LibraryEntry, deletingDownloads: Bool) {
        Task {
            do {
                try await database.removeFromLibrary(mangaID: item.id)
                if deletingDownloads {
                    ChapterDownloadEngine.perform(.delete, try database.downloadedChapterIDs(mangaID: item.id, finishedOnly: false))
                }
                // The sidebar count, and the empty library state once the last title goes.
                model.refreshLibraryCount()
            } catch {
                report(error, "Couldn’t remove \(item.title) from your library")
            }
        }
    }

    private func report(_ error: any Error, _ message: String) {
        libraryLog.error("\(message, privacy: .public): \(error.localizedDescription, privacy: .public)")
        actionError = "\(message). \(error.localizedDescription)"
    }

    /// Arrow keys: ← and → step one title, ↑ and ↓ a grid row (one row in the list).
    private func moveFocus(_ key: KeyEquivalent, in items: [LibraryEntry], proxy: ScrollViewProxy) -> KeyPress.Result {
        let row = layout == .grid ? columnCount : 1
        let step: Int
        switch key {
        case .leftArrow where layout == .grid: step = -1
        case .rightArrow where layout == .grid: step = 1
        case .upArrow: step = -row
        case .downArrow: step = row
        default: return .ignored
        }
        let current = items.firstIndex(where: { $0.id == focusedID })
        let next = current.map { $0 + step } ?? 0
        guard items.indices.contains(next) else { return .handled }
        // Scroll first so a lazy card off screen exists before it takes focus.
        proxy.scrollTo(items[next].id)
        focusedID = items[next].id
        return .handled
    }

    // MARK: Continue reading

    /// The most recently read titles that still have unread chapters, newest first.
    /// One card fills the width as in the design; more scroll sideways.
    @ViewBuilder
    private func continueReading(_ items: [LibraryEntry]) -> some View {
        Group {
            if items.count == 1, let item = items.first {
                ContinueReadingCard(item: item) { resume(item) }
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 14) {
                        ForEach(items) { item in
                            ContinueReadingCard(item: item) { resume(item) }
                                .frame(width: 460)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(.bottom, 24)
    }

    // MARK: Header and chips

    /// "Your collection" with the category chips: All first, then the categories in order.
    private func header(_ categories: [CategoryRecord]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text("Your collection")
                .yomiText(YomiTheme.title)
                .foregroundStyle(YomiTheme.Palette.text1.color)
                .layoutPriority(1)
            Spacer(minLength: 0)
            ScrollView(.horizontal) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        chip("All", id: 0)
                        ForEach(categories, id: \.id) { category in
                            chip(category.name, id: Int(category.id ?? 0))
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .scrollIndicators(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .defaultScrollAnchor(.trailing)
        }
        .padding(.bottom, 14)
    }

    /// A category chip: Liquid Glass button, prominent in signal when selected.
    @ViewBuilder
    private func chip(_ name: String, id: Int) -> some View {
        if categoryID == id {
            Button(name) {}
                .buttonStyle(.glassProminent)
                .tint(YomiTheme.Palette.signal.color)
                .accessibilityAddTraits(.isSelected)
        } else {
            Button(name) { categoryID = id }
                .buttonStyle(.glass)
        }
    }

    // MARK: Grid and list

    private func grid(_ items: [LibraryEntry]) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Self.gridSpacing, alignment: .top), count: columnCount),
            alignment: .leading, spacing: 22
        ) {
            ForEach(items) { item in
                LibraryCoverCard(item: item, isDownloaded: downloadedIDs.contains(item.id), isFocused: focusedID == item.id)
                    .modifier(interactions(item))
            }
        }
    }

    private func list(_ items: [LibraryEntry]) -> some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(items) { item in
                LibraryListRow(item: item, isDownloaded: downloadedIDs.contains(item.id), isFocused: focusedID == item.id)
                    .modifier(interactions(item))
            }
        }
    }

    private func interactions(_ item: LibraryEntry) -> TitleInteractions {
        TitleInteractions(
            item: item, isDownloaded: downloadedIDs.contains(item.id), focusedID: $focusedID,
            open: { open(item) }, markAllRead: { markAllRead(item) }, remove: { pendingRemoval = item })
    }

    // MARK: Empty states

    @ViewBuilder
    private func emptyState(_ page: LibraryPage) -> some View {
        if search.trimmingCharacters(in: .whitespaces).isEmpty, !unreadOnly, !downloadedOnly,
           let category = page.categories.first(where: { $0.id == Int64(categoryID) }) {
            EmptyStateView(
                icon: .folder, title: "Nothing in \(category.name)",
                message: "Titles you put in this category on Android appear here after an import.")
        } else {
            EmptyStateView(
                icon: .search, title: "No titles match",
                message: "Try another search or turn off the filters.")
        }
    }
}

extension LibrarySort {
    /// The name in the sort menu (not `title`, which is a case). Each sort has its natural direction.
    var menuTitle: String {
        switch self {
        case .title: "Title"
        case .lastRead: "Last Read"
        case .dateAdded: "Date Added"
        case .unreadCount: "Unread Count"
        }
    }
}

/// What a grid card or list row does: click to focus, double-click or Return to open,
/// the context menu, and one VoiceOver element with the same actions.
private struct TitleInteractions: ViewModifier {
    let item: LibraryEntry
    let isDownloaded: Bool
    var focusedID: FocusState<Int64?>.Binding
    let open: () -> Void
    let markAllRead: () -> Void
    let remove: () -> Void

    func body(content: Content) -> some View {
        content
            .id(item.id)
            .focusable()
            .focused(focusedID, equals: item.id)
            // The card draws its own focus ring in signal.
            .focusEffectDisabled()
            .onTapGesture(count: 2, perform: open)
            .simultaneousGesture(TapGesture().onEnded { focusedID.wrappedValue = item.id })
            .contextMenu {
                Button("Open", action: open)
                Button("Mark All as Read", action: markAllRead)
                    .disabled(item.unreadCount == 0)
                Divider()
                Button("Remove from Library…", role: .destructive, action: remove)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(item.title)
            .accessibilityValue(item.accessibilityValue(isDownloaded: isDownloaded))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, open)
            .accessibilityAction(named: "Mark All as Read", markAllRead)
            .accessibilityAction(named: "Remove from Library", remove)
    }
}
