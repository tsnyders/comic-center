import SwiftUI
import YomiCore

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

    @AppStorage("libraryLayout") private var layout: LibraryLayout = .grid
    /// The selected chip: a category id, or 0 for All.
    @AppStorage("libraryCategory") private var categoryID = 0
    @AppStorage("librarySort") private var sort: LibrarySort = .title
    @AppStorage("libraryUnreadOnly") private var unreadOnly = false
    /// Nil until the first read finishes, so an empty library does not flash its empty state.
    @State private var page: LibraryPage?
    /// Grid columns for the current width; also the step for ↑ and ↓.
    @State private var columnCount = 6

    private static let cardMinWidth: CGFloat = 128
    private static let gridSpacing: CGFloat = 18

    private var query: LibraryQuery {
        LibraryQuery(
            categoryID: categoryID == 0 ? nil : Int64(categoryID), sort: sort, unreadOnly: unreadOnly, search: search)
    }

    var body: some View {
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
        .onChange(of: page?.categories) { _, categories in
            // The selected category was deleted (e.g. by an import): back to All.
            if let categories, categoryID != 0, !categories.contains(where: { $0.id == Int64(categoryID) }) {
                categoryID = 0
            }
        }
        .toolbar {
            // There is no Downloaded filter: the database does not record downloads yet.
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

    /// Opens a title (wired to navigation with the card interactions).
    private func open(_ item: LibraryItem) {}

    // MARK: Continue reading

    /// The most recently read titles that still have unread chapters, newest first.
    /// One card fills the width as in the design; more scroll sideways.
    @ViewBuilder
    private func continueReading(_ items: [LibraryItem]) -> some View {
        Group {
            if items.count == 1, let item = items.first {
                ContinueReadingCard(item: item) { open(item) }
            } else {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 14) {
                        ForEach(items) { item in
                            ContinueReadingCard(item: item) { open(item) }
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

    private func grid(_ items: [LibraryItem]) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Self.gridSpacing, alignment: .top), count: columnCount),
            alignment: .leading, spacing: 22
        ) {
            ForEach(items) { item in
                LibraryCoverCard(item: item)
            }
        }
    }

    private func list(_ items: [LibraryItem]) -> some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(items) { item in
                LibraryListRow(item: item)
            }
        }
    }

    // MARK: Empty states

    @ViewBuilder
    private func emptyState(_ page: LibraryPage) -> some View {
        if search.trimmingCharacters(in: .whitespaces).isEmpty, !unreadOnly,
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
