import SwiftUI
import YomiCore

/// Browse (GlassMacBrowse): the source cards, then Popular / Latest / a genre of the
/// selected source, or a search of it from the toolbar field, as a paged cover grid.
/// The ScrollView always exists, so its tasks run in every state.
struct BrowseView: View {
    let search: String
    let onOpen: (TitleRoute) -> Void

    /// The selected source, kept between launches.
    @AppStorage("browseSource") private var storedSourceID = OnlineSources.defaultID
    @AppStorage(YomiSettings.showsNSFWSourcesKey) private var showsNSFW = false
    @State private var model: BrowseModel
    /// Popular, Latest or a genre; a search replaces it while the field has text.
    @State private var chosen: BrowseListing = .popular
    @State private var columnCount = 6

    private static let cardMinWidth: CGFloat = 128
    private static let gridSpacing: CGFloat = 18

    init(database: AppDatabase, search: String, onOpen: @escaping (TitleRoute) -> Void) {
        self.search = search
        self.onOpen = onOpen
        _model = State(initialValue: BrowseModel(database: database, sourceID: OnlineSources.defaultID))
    }

    /// The stored id, or the default source if the stored one is gone or a hidden 18+ source.
    private var sourceID: String {
        OnlineSources.browseSourceID(storedSourceID, showingNSFW: showsNSFW)
    }

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var listing: BrowseListing { query.isEmpty ? chosen : .search(query) }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                BrowseSourceCards(selectedID: sourceID) { select($0) }
                BrowseListingBar(
                    sourceID: sourceID, listing: model.feed.listing, isSearching: !query.isEmpty,
                    genres: model.genres[sourceID] ?? [], chosen: $chosen)
                BrowseResults(model: model, columnCount: columnCount) { open($0) }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            let content = width - 48
            columnCount = max(1, Int((content + Self.gridSpacing) / (Self.cardMinWidth + Self.gridSpacing)))
        }
        .background(YomiTheme.Palette.canvas.color)
        .task(id: BrowseKey(sourceID: sourceID, listing: listing)) { await show() }
        .task(id: sourceID) { await model.loadGenres(sourceID: sourceID) }
        .task(id: sourceID) { await model.observeLibrary(sourceID: sourceID) }
        .alert(
            "Couldn’t open this title",
            isPresented: Binding(get: { model.openError != nil }, set: { if !$0 { model.openError = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(model.openError ?? "")
        }
    }

    /// Loads the listing; a search waits until typing pauses.
    private func show() async {
        let sourceID = self.sourceID, listing = self.listing
        if case .search = listing {
            try? await Task.sleep(for: .milliseconds(350))
            if Task.isCancelled { return }
        }
        await model.show(sourceID: sourceID, listing: listing)
    }

    private func select(_ id: String) {
        guard id != sourceID else { return }
        storedSourceID = id
        chosen = .popular
    }

    private func open(_ summary: MangaSummary) {
        Task {
            if let route = await model.open(summary) { onOpen(route) }
        }
    }
}

/// What the feed task restarts on.
private struct BrowseKey: Hashable {
    let sourceID: String
    let listing: BrowseListing
}

extension BrowseListing {
    /// The heading over the results (.y-section__title).
    func heading(sourceName: String) -> String {
        switch self {
        case .popular: "Popular on \(sourceName)"
        case .latest: "Latest on \(sourceName)"
        case .genre(let genre): "\(genre.name) on \(sourceName)"
        case .search(let query): "Results for “\(query)” on \(sourceName)"
        }
    }

    /// The listing in a status line: "Couldn’t load popular titles".
    var noun: String {
        switch self {
        case .popular: "popular titles"
        case .latest: "latest titles"
        case .genre(let genre): genre.name
        case .search: "results"
        }
    }

    var genre: GenreOption? {
        if case .genre(let genre) = self { genre } else { nil }
    }
}

/// The heading, then Popular / Latest / Genres as glass chips. Hidden chips while searching:
/// the search replaces the listing until the field is cleared.
private struct BrowseListingBar: View {
    let sourceID: String
    let listing: BrowseListing
    let isSearching: Bool
    let genres: [GenreOption]
    @Binding var chosen: BrowseListing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(listing.heading(sourceName: SourceRegistry.name(of: sourceID)))
                .yomiText(YomiTheme.title)
                .foregroundStyle(YomiTheme.Palette.text1.color)
                .lineLimit(1)
            Spacer(minLength: 12)
            if !isSearching {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        chip("Popular", .popular)
                        chip("Latest", .latest)
                        if !genres.isEmpty { genreMenu }
                    }
                }
            }
        }
        .padding(.top, 24)
        .padding(.bottom, 14)
    }

    @ViewBuilder
    private func chip(_ name: String, _ value: BrowseListing) -> some View {
        if chosen == value {
            Button(name) {}
                .buttonStyle(.glassProminent)
                .tint(YomiTheme.Palette.signal.color)
                .accessibilityAddTraits(.isSelected)
        } else {
            Button(name) { chosen = value }
                .buttonStyle(.glass)
        }
    }

    @ViewBuilder
    private var genreMenu: some View {
        let menu = Menu(chosen.genre?.name ?? "Genres") {
            ForEach(genres, id: \.id) { genre in
                Button(genre.name) { chosen = .genre(genre) }
            }
        }
        .menuStyle(.button)
        if chosen.genre != nil {
            menu
                .buttonStyle(.glassProminent)
                .tint(YomiTheme.Palette.signal.color)
                .accessibilityAddTraits(.isSelected)
        } else {
            menu.buttonStyle(.glass)
        }
    }
}
