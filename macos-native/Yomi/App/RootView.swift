import AppKit
import SwiftUI
import UniformTypeIdentifiers
import YomiCore

enum AppSection: String, CaseIterable, Identifiable {
    case library, updates, history, browse, downloads

    var id: Self { self }

    var title: String {
        switch self {
        case .library: "Library"
        case .updates: "Updates"
        case .history: "History"
        case .browse: "Browse"
        case .downloads: "Downloads"
        }
    }

    var icon: YomiIcon {
        switch self {
        case .library: .book
        case .updates: .bell
        case .history: .clock
        case .browse: .compass
        case .downloads: .download
        }
    }
}

/// The main window: the system sidebar (Liquid Glass on macOS 26) and the selected section.
struct RootView: View {
    @Environment(AppModel.self) private var model
    /// The selected section, kept between launches.
    @AppStorage("selectedSection") private var section: AppSection = .library
    /// The toolbar search: Library, History and Updates filter by title; Browse searches the selected source.
    @State private var searchText = ""
    /// Browse's selected source, for the search prompt.
    @AppStorage("browseSource") private var browseSourceID = OnlineSources.defaultID
    @AppStorage(YomiSettings.showsNSFWSourcesKey) private var showsNSFWSources = false
    /// Titles pushed over the section; cleared when the section changes.
    @State private var path: [TitleRoute] = []
    /// Chapters queued or downloading, for the Downloads badge.
    @State private var activeDownloads = 0

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            // The List wants an optional selection; clicking empty space keeps the current section.
            List(selection: Binding<AppSection?>(get: { section }, set: { if let new = $0 { section = new } })) {
                // Groups as in GlassMacLibrary: Library, then Discover.
                Section {
                    row(.library)
                    row(.history)
                    row(.downloads)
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
            NavigationStack(path: $path) {
                SectionView(section: $section, searchText: searchText) { path.append($0) }
                    .navigationDestination(for: TitleRoute.self) { TitleDetailView(route: $0) }
            }
        }
        // The split view adds the system sidebar toggle to the toolbar itself; on macOS 26
        // toolbar items and the search field get Liquid Glass without extra styling.
        .searchable(text: $searchText, placement: .toolbar, prompt: searchPrompt)
        .onChange(of: section) {
            path = []
            searchText = ""
        }
        .frame(minWidth: 820, minHeight: 540)
        // The automatic Update Library check, once per launch.
        .task { await model.updateLibraryIfDue() }
        .task(id: model.database.map { ObjectIdentifier($0) }) { await observeActiveDownloads() }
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
        .alert("Couldn’t back up", isPresented: Binding(
            get: { model.backupError != nil },
            set: { if !$0 { model.backupError = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(model.backupError ?? "")
        }
        .alert(model.backupNotice?.title ?? "", isPresented: Binding(
            get: { model.backupNotice != nil },
            set: { if !$0 { model.backupNotice = nil } }
        ), presenting: model.backupNotice) { notice in
            Button("OK") {}
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([notice.file]) }
        } message: { notice in
            Text(notice.message)
        }
    }
}

extension RootView {
    private func observeActiveDownloads() async {
        guard let database = model.database else { return }
        do {
            for try await count in database.activeDownloadCount() { activeDownloads = count }
        } catch {
            // Cancelled with the window; a read error keeps the last count.
        }
    }

    /// The sidebar count: titles in the library, chapters waiting to download.
    private func badgeCount(_ item: AppSection) -> Int {
        switch item {
        case .library: model.libraryCount
        case .downloads: activeDownloads
        case .updates, .history, .browse: 0
        }
    }

    private var searchPrompt: String {
        section == .browse ? "Search \(SourceRegistry.name(of: OnlineSources.browseSourceID(browseSourceID, showingNSFW: showsNSFWSources)))" : "Search"
    }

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
        // The count in Space Mono (.g-count); none at zero.
        .badge(badgeCount(item) > 0
            ? Text(badgeCount(item), format: .number).font(Font(YomiTheme.nsFont(.mono, size: 11, weight: 400)))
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

/// One section's content.
private struct SectionView: View {
    @Environment(AppModel.self) private var model
    @Binding var section: AppSection
    let searchText: String
    let open: (TitleRoute) -> Void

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
                if let database = model.database {
                    LibraryView(database: database, search: searchText, onOpen: open)
                }
            case .updates:
                if let database = model.database {
                    UpdatesView(database: database, search: searchText, onOpen: open)
                }
            case .history:
                if let database = model.database {
                    HistoryView(database: database, search: searchText, onOpen: open)
                }
            case .browse:
                if let database = model.database {
                    BrowseView(database: database, search: searchText, onOpen: open)
                }
            case .downloads:
                if let database = model.database {
                    DownloadsScreen(database: database, search: searchText, onOpen: open)
                }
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
