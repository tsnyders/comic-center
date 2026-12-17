import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case library, updates, history, browse

    var id: Self { self }

    var title: String {
        switch self {
        case .library: "Library"
        case .updates: "Updates"
        case .history: "History"
        case .browse: "Browse"
        }
    }

    var icon: YomiIcon {
        switch self {
        case .library: .book
        case .updates: .bell
        case .history: .clock
        case .browse: .compass
        }
    }
}

/// The main window: the system sidebar (Liquid Glass on macOS 26) and the selected section.
struct RootView: View {
    /// The selected section, kept between launches.
    @AppStorage("selectedSection") private var section: AppSection = .library
    /// Not wired to anything yet; Library and Browse filter by it in later steps.
    @State private var searchText = ""

    var body: some View {
        NavigationSplitView {
            // The List wants an optional selection; clicking empty space keeps the current section.
            List(selection: Binding<AppSection?>(get: { section }, set: { if let new = $0 { section = new } })) {
                ForEach(AppSection.allCases) { item in
                    Label {
                        Text(item.title)
                    } icon: {
                        Image(item.icon)
                            .resizable()
                            .frame(width: 18, height: 18)
                            .foregroundStyle(YomiTheme.Palette.signal.color)
                    }
                    .tag(item)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 232)
        } detail: {
            SectionView(section: section)
        }
        // The split view adds the system sidebar toggle to the toolbar itself; on macOS 26
        // toolbar items and the search field get Liquid Glass without extra styling.
        .searchable(text: $searchText, placement: .toolbar, prompt: "Search")
        .frame(minWidth: 820, minHeight: 540)
    }
}

/// One section's content. Each is an empty state until its screen is built.
private struct SectionView: View {
    let section: AppSection

    var body: some View {
        Group {
            switch section {
            case .library:
                EmptyStateView(
                    icon: .book, title: "Your library is empty",
                    message: "Titles you add from Browse or import from a backup show up here.")
            case .updates:
                EmptyStateView(
                    icon: .bell, title: "No new chapters",
                    message: "New chapters of titles in your library appear here.")
            case .history:
                EmptyStateView(
                    icon: .clock, title: "Nothing read yet",
                    message: "Chapters you open are listed here, newest first.")
            case .browse:
                EmptyStateView(
                    icon: .compass, title: "Browse sources",
                    message: "MangaDex, AllManga and Asura Scans arrive here in a later step.")
            }
        }
        .navigationTitle(section.title)
    }
}

/// Shown instead of the library when the database cannot be opened.
struct DatabaseErrorView: View {
    @Environment(AppModel.self) private var model
    let message: String

    var body: some View {
        EmptyStateView(icon: .x, title: "Can’t open your library", message: message) {
            Button("Try Again") { model.openDatabase() }
                .buttonStyle(.glass)
        }
        .textSelection(.enabled)
        .frame(minWidth: 820, minHeight: 540)
    }
}
