import SwiftUI
import UniformTypeIdentifiers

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
    @Environment(AppModel.self) private var model
    /// The selected section, kept between launches.
    @AppStorage("selectedSection") private var section: AppSection = .library
    /// Not wired to anything yet; Library and Browse filter by it in later steps.
    @State private var searchText = ""

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            // The List wants an optional selection; clicking empty space keeps the current section.
            List(selection: Binding<AppSection?>(get: { section }, set: { if let new = $0 { section = new } })) {
                // Groups as in GlassMacLibrary: Library, then Discover.
                Section {
                    row(.library)
                    row(.history)
                } header: {
                    header("Library")
                }
                Section {
                    row(.browse)
                    row(.updates)
                } header: {
                    header("Discover")
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 232)
        } detail: {
            SectionView(section: $section)
        }
        // The split view adds the system sidebar toggle to the toolbar itself; on macOS 26
        // toolbar items and the search field get Liquid Glass without extra styling.
        .searchable(text: $searchText, placement: .toolbar, prompt: "Search")
        .frame(minWidth: 820, minHeight: 540)
        // Android backups are yomi_backup_*.json files.
        .fileImporter(isPresented: $model.isChoosingBackup, allowedContentTypes: [.json]) { result in
            model.backupChosen(result)
        }
        .sheet(isPresented: Binding(
            get: { model.importFlow.isPresenting },
            set: { if !$0 { model.dismissImport() } }
        )) {
            ImportBackupSheet()
                .environment(model)
        }
    }
}

extension RootView {
    /// A sidebar row (.g-side__item): 18pt icon in signal, label 13/500 in text-1.
    private func row(_ item: AppSection) -> some View {
        Label {
            Text(item.title)
                .yomiText(YomiTheme.label)
                .foregroundStyle(YomiTheme.Palette.text1.color)
        } icon: {
            Image(item.icon)
                .resizable()
                .frame(width: 18, height: 18)
                .foregroundStyle(YomiTheme.Palette.signal.color)
        }
        // The title count in Space Mono (.g-count); none while the library is empty.
        .badge(item == .library && model.libraryCount > 0
            ? Text(model.libraryCount, format: .number).font(Font(YomiTheme.nsFont(.mono, size: 11, weight: 400)))
            : nil)
        .tag(item)
    }

    /// A sidebar group label (.g-side__label): 11/600 in text-2.
    private func header(_ title: String) -> some View {
        Text(title)
            .font(Font(YomiTheme.nsFont(.sans, size: 11, weight: 600)))
            .foregroundStyle(YomiTheme.Palette.text2.color)
    }
}

/// One section's content. Each is an empty state until its screen is built.
private struct SectionView: View {
    @Environment(AppModel.self) private var model
    @Binding var section: AppSection

    var body: some View {
        Group {
            switch section {
            case .library where model.libraryCount == 0:
                EmptyStateView(
                    icon: .book, title: "Your library is empty",
                    message: "Bring your library over from the Android app, or add titles from Browse."
                ) {
                    // One glass group, as the design groups related toolbar controls.
                    GlassEffectContainer(spacing: 12) {
                        HStack(spacing: 12) {
                            Button("Import Android backup…") { model.chooseBackup() }
                                .buttonStyle(.glassProminent)
                                .tint(YomiTheme.Palette.signal.color)
                                .disabled(!model.canImport)
                            Button("Browse sources") { section = .browse }
                                .buttonStyle(.glass)
                        }
                    }
                }
            case .library:
                EmptyStateView(
                    icon: .book,
                    title: model.libraryCount == 1 ? "1 title in your library" : "\(model.libraryCount) titles in your library",
                    message: "The library grid with covers and progress comes in the next step.")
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
        .toolbar {
            if section == .library {
                ToolbarItem(placement: .primaryAction) {
                    Button { model.chooseBackup() } label: {
                        Label { Text("Import Android Backup…") } icon: { Image(YomiIcon.plus) }
                    }
                    .help("Import Android Backup…")
                    .disabled(!model.canImport)
                }
            }
        }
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
