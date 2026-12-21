import SwiftUI
import YomiCore

/// The results of the feed. Every phase shows something: a spinner, the error with Retry,
/// an empty state, or the grid with a footer that loads the next page or offers Retry.
struct BrowseResults: View {
    let model: BrowseModel
    let columnCount: Int
    let open: (MangaSummary) -> Void

    var body: some View {
        let feed = model.feed
        if feed.items.isEmpty {
            emptyFeed(feed)
                .frame(maxWidth: .infinity, minHeight: 320)
        } else {
            grid(feed.items)
            BrowseFooter(
                phase: feed.phase, listing: feed.listing, siteCheckURL: model.siteCheckURL,
                loadMore: { model.loadMore() }, retry: { model.retry() })
        }
    }

    @ViewBuilder
    private func emptyFeed(_ feed: BrowseFeed) -> some View {
        switch feed.phase {
        case .idle, .loading:
            ProgressView("Loading \(feed.listing.noun)…")
                .yomiText(YomiTheme.label)
                .foregroundStyle(YomiTheme.Palette.text2.color)
        case .failed(let message):
            EmptyStateView(icon: .cloud, title: "Couldn’t load \(feed.listing.noun)", message: message) {
                if let url = model.siteCheckURL {
                    VerifyInBrowserButton(url: { url }) { model.retry() }
                        .buttonStyle(.glassProminent)
                }
                Button("Retry") { model.retry() }
                    .buttonStyle(.glass)
            }
            .textSelection(.enabled)
        case .finished:
            if case .search(let query) = feed.listing {
                EmptyStateView(
                    icon: .search, title: "No results for “\(query)”",
                    message: "Try another spelling, or search a different source.")
            } else {
                EmptyStateView(
                    icon: .compass, title: "Nothing here yet",
                    message: "\(SourceRegistry.name(of: feed.sourceID)) returned no titles for this list.")
            }
        }
    }

    private func grid(_ items: [MangaSummary]) -> some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: columnCount),
            alignment: .leading, spacing: 22
        ) {
            ForEach(items, id: \.id) { item in
                Button { open(item) } label: {
                    BrowseResultCard(
                        summary: item, sourceID: model.feed.sourceID,
                        inLibrary: model.libraryIDs.contains(item.id), isOpening: model.openingID == item.id)
                }
                .buttonStyle(.plain)
                .disabled(model.openingID != nil)
                // The last results ask for the next page before the footer is reached.
                .onAppear { if model.isNearEnd(item.id) { model.loadMore() } }
            }
        }
    }
}

/// Under the grid: loading the next page, the failure with Retry, or the end of the list.
private struct BrowseFooter: View {
    let phase: BrowseFeed.Phase
    let listing: BrowseListing
    let siteCheckURL: URL?
    let loadMore: () -> Void
    let retry: () -> Void

    var body: some View {
        Group {
            switch phase {
            case .idle, .loading:
                ProgressView()
                    .controlSize(.small)
            case .failed(let message):
                HStack(spacing: 10) {
                    Text("Couldn’t load more \(listing.noun). \(message)")
                        .yomiText(YomiTheme.bodyS)
                        .foregroundStyle(YomiTheme.Palette.text2.color)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    if let siteCheckURL {
                        VerifyInBrowserButton(url: { siteCheckURL }, retry: retry)
                            .buttonStyle(.glassProminent)
                    }
                    Button("Retry", action: retry)
                        .buttonStyle(.glass)
                }
            case .finished:
                Text("End of the list")
                    .yomiText(YomiTheme.caption)
                    .foregroundStyle(YomiTheme.Palette.text3.color)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .padding(.top, 12)
        // Shown near the bottom while more pages exist: ask for the next one. Keyed on the
        // phase so a page that ends back in .idle asks again while the footer is still on screen.
        .task(id: phase) {
            if phase == .idle { loadMore() }
        }
    }
}

/// A result (.y-cover-card): 2:3 cover with the source's image headers, "In library" mark, title.
private struct BrowseResultCard: View {
    let summary: MangaSummary
    let sourceID: String
    let inLibrary: Bool
    let isOpening: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: YomiTheme.Radius.cover)
        VStack(alignment: .leading, spacing: 0) {
            CoverImage(url: summary.coverURL, sourceID: sourceID)
                .aspectRatio(2 / 3, contentMode: .fit)
                .clipShape(shape)
                .overlay { shape.strokeBorder(YomiTheme.Palette.border1.color, lineWidth: 0.5) }
                .overlay(alignment: .topLeading) {
                    if inLibrary { InLibraryMark().padding(8) }
                }
                .overlay {
                    if isOpening { ProgressView().controlSize(.small) }
                }
                // A shape's shadow is cheap; a shadow on the image would render offscreen.
                .background(shape.fill(YomiTheme.Palette.surface2.color).shadow(color: .black.opacity(0.14), radius: 6, y: 3))
            Text(summary.title)
                .font(Font(YomiTheme.nsFont(.sans, size: 13, weight: 600)))
                .foregroundStyle(YomiTheme.Palette.text1.color)
                .lineLimit(2, reservesSpace: true)
                .padding(.top, 8)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary.title)
        .accessibilityValue(inLibrary ? "In library" : "")
        .accessibilityAddTraits(.isButton)
        .help(summary.title)
    }
}

/// The "In library" mark on a result's cover, in signal like the selected chips.
private struct InLibraryMark: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(YomiIcon.check)
                .resizable()
                .frame(width: 10, height: 10)
            Text("In library")
                .font(Font(YomiTheme.nsFont(.sans, size: 10, weight: 600)))
        }
        .foregroundStyle(YomiTheme.Palette.onSignal.color)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(YomiTheme.Palette.signal.color, in: RoundedRectangle(cornerRadius: YomiTheme.Radius.xs))
    }
}
