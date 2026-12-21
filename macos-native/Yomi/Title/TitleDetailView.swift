import os
import SwiftUI
import YomiCore

private let titleLog = Logger(subsystem: "com.comiccenter.yomi.mac", category: "title")

/// A title pushed from the library (or, later, from Browse).
struct TitleRoute: Hashable {
    let id: Int64
    let title: String
}

/// The title screen (GlassMacTitleDetail): the banner header over the chapter list.
/// The header stays put and the list scrolls, so long series keep the actions in reach.
struct TitleDetailView: View {
    @Environment(AppModel.self) private var app
    let route: TitleRoute

    var body: some View {
        if let database = app.database {
            TitleDetailScreen(database: database, route: route)
        } else {
            EmptyStateView(icon: .x, title: "Can’t open your library", message: "The library database is not open.")
                .navigationTitle(route.title)
                .onAppear { titleLog.error("Title \(route.id) opened without a database") }
        }
    }
}

private struct TitleDetailScreen: View {
    @State private var detail: TitleDetailModel
    @Environment(\.openURL) private var openURL
    @Environment(\.openWindow) private var openWindow
    private let routeTitle: String

    init(database: AppDatabase, route: TitleRoute) {
        _detail = State(initialValue: TitleDetailModel(database: database, mangaID: route.id))
        routeTitle = route.title
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(YomiTheme.Palette.canvas.color)
            .navigationTitle(detail.page?.manga.title ?? routeTitle)
            .toolbar { toolbar }
            .task { await detail.observe() }
            .task { await detail.observeDownloads() }
    }

    @ViewBuilder
    private var content: some View {
        if let page = detail.page {
            VStack(alignment: .leading, spacing: 16) {
                if let error = detail.refreshError {
                    RefreshErrorBanner(message: error, siteCheckURL: detail.siteCheckURL) { detail.refresh() }
                }
                TitleHeader(page: page, detail: detail, read: read)
                ChapterSection(page: page, detail: detail, read: read)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
        } else if detail.isMissing {
            EmptyStateView(
                icon: .book, title: "This title is gone",
                message: "It was removed from the database, perhaps by a backup import.")
        } else {
            // Never empty: modifiers on an empty view are dropped, so the title, toolbar,
            // background and the .task that loads the page would never run.
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Opens the chapter in a reader window, or brings its window forward.
    private func read(_ chapter: ChapterRecord) {
        guard let id = chapter.id else { return }
        openWindow(id: "reader", value: ReaderRoute(mangaID: detail.mangaID, chapterID: id))
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if detail.isRefreshing {
                ProgressView()
                    .controlSize(.small)
                    .help("Checking the source for new chapters")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { detail.refresh() } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .keyboardShortcut("r", modifiers: .command)
            .help("Refresh from Source")
            .disabled(!detail.canRefresh || detail.isRefreshing)
        }
        ToolbarItem(placement: .primaryAction) {
            ReadingModeMenu(detail: detail)
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                if let url = detail.page?.manga.url { openURL(url) }
            } label: {
                Label("Open in Browser", systemImage: "safari")
            }
            .help("Open in Browser")
            .disabled(detail.page?.manga.url == nil)
        }
    }
}

/// The title's reading direction, stored per title; the reader follows it.
private struct ReadingModeMenu: View {
    let detail: TitleDetailModel

    private var mode: Binding<MangaRecord.ReadingMode> {
        Binding(
            get: { detail.page?.manga.effectiveReadingMode(preferred: YomiSettings.preferredReadingMode) ?? .rightToLeft },
            set: { detail.setReadingMode($0) })
    }

    var body: some View {
        Menu {
            Picker("Reading Direction", selection: mode) {
                ForEach(MangaRecord.ReadingMode.allCases, id: \.self) { mode in
                    Text(mode.menuTitle).tag(mode)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Reading Direction", systemImage: "arrow.left.arrow.right")
        }
        .help("Reading Direction")
        .disabled(detail.page == nil)
    }
}

extension MangaRecord.ReadingMode {
    var menuTitle: String {
        switch self {
        case .leftToRight: "Left to Right"
        case .rightToLeft: "Right to Left"
        case .vertical: "Vertical Scroll"
        }
    }
}

/// A failed refresh: the reason and Retry. The stored page stays usable underneath.
private struct RefreshErrorBanner: View {
    let message: String
    let siteCheckURL: URL?
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(YomiTheme.Palette.warning.color)
            Text("Couldn’t refresh from the source. \(message)")
                .yomiText(YomiTheme.bodyS)
                .foregroundStyle(YomiTheme.Palette.text1.color)
                .lineLimit(2)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            if let siteCheckURL {
                VerifyInBrowserButton(url: { siteCheckURL }, retry: retry)
                    .buttonStyle(.glassProminent)
            }
            Button("Retry", action: retry)
                .buttonStyle(.glass)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(
            .regular.tint(YomiTheme.Palette.warning.color.opacity(0.18)),
            in: RoundedRectangle(cornerRadius: YomiTheme.Radius.md, style: .continuous))
    }
}
