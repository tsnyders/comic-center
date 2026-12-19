import os
import SwiftUI
import YomiCore

private let downloadsScreenLog = Logger(subsystem: "com.comiccenter.yomi.mac", category: "downloads")

/// The Downloads screen's two lists.
enum DownloadsTab: String, CaseIterable {
    case queue, downloaded

    var title: String {
        switch self {
        case .queue: "Queue"
        case .downloaded: "Downloaded"
        }
    }
}

/// The Downloads section: the queue across titles, grouped by title, and the titles with
/// downloaded chapters with the space they use. Both follow the database live.
struct DownloadsScreen: View {
    let database: AppDatabase
    /// The toolbar search; titles containing it are shown.
    var search = ""
    /// Pushes a title's page.
    let onOpen: (TitleRoute) -> Void

    @AppStorage("downloadsTab") private var tab: DownloadsTab = .queue
    /// Nil until the first read finishes; a spinner shows meanwhile, so the screen is never blank.
    @State private var overview: DownloadsOverview?
    @State private var isConfirmingCancelAll = false
    /// The title waiting for the Delete confirmation on the Downloaded list.
    @State private var pendingDelete: DownloadedTitle?
    @State private var failure: String?

    var body: some View {
        ZStack {
            if let overview {
                switch tab {
                case .queue: queue(overview)
                case .downloaded: downloaded(overview)
                }
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(YomiTheme.Palette.canvas.color)
        .safeAreaInset(edge: .top, spacing: 0) { tabPicker }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
        .task { await observe() }
        .toolbar { toolbar }
        .confirmationDialog("Cancel every download in the queue?", isPresented: $isConfirmingCancelAll) {
            Button("Cancel All Downloads", role: .destructive) {
                ChapterDownloadEngine.perform(.delete, ids { $0 != .done })
            }
        } message: {
            Text("Pages already downloaded for these chapters are deleted. Finished chapters stay.")
        }
        .confirmationDialog(
            "Delete the downloads of \(pendingDelete?.title ?? "this title")?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { title in
            Button("Delete Downloads", role: .destructive) { deleteDownloads(title) }
        } message: { title in
            Text("\(title.chapterCount, format: .number) chapters, \(title.bytes.formatted(.byteCount(style: .file))). They can be downloaded again.")
        }
        .alert("Couldn’t change Downloads", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func observe() async {
        do {
            for try await overview in database.downloadsOverview() {
                self.overview = overview
            }
        } catch is CancellationError {
        } catch {
            downloadsScreenLog.error("Downloads observation failed: \(error.localizedDescription, privacy: .public)")
            overview = overview ?? DownloadsOverview()
        }
    }

    // MARK: Chrome

    private var tabPicker: some View {
        Picker("Show", selection: $tab) {
            ForEach(DownloadsTab.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
    }

    /// The space every download uses, partly downloaded chapters included.
    private var footer: some View {
        HStack {
            Spacer()
            Text(footerText)
                .font(Font(YomiTheme.nsFont(.mono, size: 11, weight: 400)))
                .foregroundStyle(YomiTheme.Palette.text2.color)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: Capsule())
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
    }

    private var footerText: String {
        guard let overview else { return "—" }
        let space = overview.totalBytes.formatted(.byteCount(style: .file))
        let active = overview.activeCount
        return active > 0 ? "\(active) in line · \(space) on disk" : "\(space) on disk"
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if tab == .queue {
                let active = ids { $0 == .queued || $0 == .downloading }
                if active.isEmpty {
                    Button("Resume All") { ChapterDownloadEngine.perform(.resume, ids { $0 == .paused }) }
                        .disabled(ids { $0 == .paused }.isEmpty)
                        .help("Resume every paused download")
                } else {
                    Button("Pause All") { ChapterDownloadEngine.perform(.pause, active) }
                        .help("Pause every download; downloaded pages are kept")
                }
                Button("Retry Failed") { ChapterDownloadEngine.perform(.retry, ids { $0 == .failed }) }
                    .disabled(ids { $0 == .failed }.isEmpty)
                    .help("Put failed downloads back in line")
                Button("Clear Finished", action: clearFinished)
                    .disabled(ids { $0 == .done }.isEmpty)
                    .help("Hide finished downloads from the queue; the chapters stay downloaded")
                Button("Cancel All…", role: .destructive) { isConfirmingCancelAll = true }
                    .disabled(ids { $0 != .done }.isEmpty)
                    .help("Cancel every download in the queue")
            }
        }
    }

    /// Every queued chapter (not only the searched ones) in a matching state.
    private func ids(_ matching: (ChapterDownloadRecord.State) -> Bool) -> [Int64] {
        (overview?.queue ?? []).filter { matching($0.download.state) }.map(\.id)
    }

    private var isSearching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    private func matches(_ title: String) -> Bool {
        let text = search.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || title.localizedCaseInsensitiveContains(text)
    }

    // MARK: Queue

    @ViewBuilder
    private func queue(_ overview: DownloadsOverview) -> some View {
        let groups = overview.groups.filter { matches($0.title) }
        if groups.isEmpty {
            if isSearching {
                EmptyStateView(icon: .search, title: "No downloads match", message: "Try another title.")
            } else {
                EmptyStateView(
                    icon: .download, title: "Nothing in the queue",
                    message: "Chapters you download from a title’s page wait here until they are on your Mac."
                ) {
                    if !overview.titles.isEmpty {
                        Button("Show Downloaded") { tab = .downloaded }
                            .buttonStyle(.glass)
                    }
                }
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(groups) { group in
                        DownloadQueueGroupCard(group: group) { open(group.id, group.title) }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
            }
        }
    }

    // MARK: Downloaded

    @ViewBuilder
    private func downloaded(_ overview: DownloadsOverview) -> some View {
        let titles = overview.titles.filter { matches($0.title) }
        if titles.isEmpty {
            if isSearching {
                EmptyStateView(icon: .search, title: "No downloads match", message: "Try another title.")
            } else {
                EmptyStateView(
                    icon: .download, title: "No downloaded chapters",
                    message: "Finished downloads are listed here by title, with the space they use.")
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(titles) { title in
                        DownloadedTitleRow(title: title) {
                            open(title.id, title.title)
                        } delete: {
                            pendingDelete = title
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
            }
        }
    }

    // MARK: Actions

    private func open(_ mangaID: Int64, _ title: String) {
        onOpen(TitleRoute(id: mangaID, title: title))
    }

    private func clearFinished() {
        Task {
            do {
                try await database.clearFinishedDownloads()
            } catch {
                downloadsScreenLog.error("Clear Finished failed: \(error.localizedDescription, privacy: .public)")
                failure = error.localizedDescription
            }
        }
    }

    private func deleteDownloads(_ title: DownloadedTitle) {
        do {
            let chapterIDs = try database.downloadedChapterIDs(mangaID: title.id)
            downloadsScreenLog.info("Deleting \(chapterIDs.count) downloaded chapters of title \(title.id)")
            ChapterDownloadEngine.perform(.delete, chapterIDs)
        } catch {
            downloadsScreenLog.error("Delete downloads failed: \(error.localizedDescription, privacy: .public)")
            failure = error.localizedDescription
        }
    }
}

// MARK: Rows

/// One title's chapters in the queue: a glass card with the cover and title over the rows.
private struct DownloadQueueGroupCard: View {
    let group: DownloadQueueGroup
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                CoverImage(url: group.coverURL, sourceID: group.sourceID)
                    .frame(width: 28, height: 42)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.title)
                        .yomiText(YomiTheme.labelXl)
                        .foregroundStyle(YomiTheme.Palette.text1.color)
                        .lineLimit(1)
                    Text(group.items.count == 1 ? "1 chapter" : "\(group.items.count) chapters")
                        .yomiText(YomiTheme.labelSm)
                        .foregroundStyle(YomiTheme.Palette.text2.color)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .onTapGesture(perform: open)
            .help("Open \(group.title)")
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits([.isHeader, .isButton])
            .accessibilityAction(.default, open)

            ForEach(group.items) { item in
                DownloadQueueRow(item: item, group: group, open: open)
            }
        }
        .padding(8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: YomiTheme.Radius.md))
    }
}

/// A chapter in the queue: its state (click to pause, resume or retry), the chapter, the
/// progress, and a menu. Clicking the row opens the title; unfinished rows drag to reorder.
private struct DownloadQueueRow: View {
    let item: DownloadQueueItem
    let group: DownloadQueueGroup
    let open: () -> Void

    @State private var isHovered = false
    @State private var isTargeted = false

    private var download: ChapterDownloadRecord { item.download }

    /// Failed on a Cloudflare check: Verify in Browser, then retry every chapter of the title that failed the same way.
    private var needsSiteCheck: Bool { Self.needsSiteCheck(download) }

    private static func needsSiteCheck(_ download: ChapterDownloadRecord) -> Bool {
        download.state == .failed && download.error == SiteCheckRequired.message
    }

    private var verifyButton: some View {
        let ids = group.items.filter { (other: DownloadQueueItem) in Self.needsSiteCheck(other.download) }.map(\DownloadQueueItem.id)
        return VerifyInBrowserButton(
            url: { await ChapterDownloadEngine.siteCheckURL(chapterID: item.id, sourceID: item.sourceID) },
            retry: { ChapterDownloadEngine.perform(.retry, ids) })
    }

    private var status: String {
        switch download.state {
        case .done: "Downloaded · \(download.bytes.formatted(.byteCount(style: .file)))"
        case .paused where download.pagesTotal > 0: "Paused · \(download.pagesDone) of \(download.pagesTotal) pages"
        default: ChapterDownloadIndicator.describe(download)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            ChapterDownloadIndicator(chapterID: item.id, download: download, showsIdle: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.chapterLabel)
                    .yomiText(YomiTheme.label)
                    .foregroundStyle(YomiTheme.Palette.text1.color)
                    .lineLimit(1)
                Text(status)
                    .yomiText(YomiTheme.labelSm)
                    .foregroundStyle(
                        download.state == .failed ? YomiTheme.Palette.warning.color : YomiTheme.Palette.text2.color)
                    .lineLimit(1)
                    .help(status)
            }
            Spacer(minLength: 12)
            if needsSiteCheck {
                verifyButton
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
            if download.state == .downloading || download.state == .paused, download.pagesTotal > 0 {
                ProgressBar(value: download.progress)
                    .frame(width: 120)
                    .animation(.linear(duration: 0.2), value: download.progress)
            }
            Menu {
                actions
            } label: {
                Image(YomiIcon.dots)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
            .accessibilityLabel("More for \(item.chapterLabel)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background {
            RoundedRectangle(cornerRadius: YomiTheme.Radius.sm)
                .fill(isHovered || isTargeted ? YomiTheme.Palette.signalSubtle.color : .clear)
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: open)
        .contextMenu { actions }
        .modifier(Reorderable(item: item, group: group, isTargeted: $isTargeted))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.chapterLabel)
        .accessibilityValue(status)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
        .accessibilityActions { actions }
    }

    @ViewBuilder
    private var actions: some View {
        switch download.state {
        case .queued, .downloading:
            Button("Pause") { ChapterDownloadEngine.perform(.pause, [item.id]) }
        case .paused:
            Button("Resume") { ChapterDownloadEngine.perform(.resume, [item.id]) }
        case .failed:
            if needsSiteCheck { verifyButton }
            Button("Retry") { ChapterDownloadEngine.perform(.retry, [item.id]) }
        case .done:
            EmptyView()
        }
        if download.state != .done {
            Divider()
            Button("Move Up") { move(by: -1) }
                .disabled(group.order(moving: item.id, by: -1) == nil)
            Button("Move Down") { move(by: 1) }
                .disabled(group.order(moving: item.id, by: 1) == nil)
        }
        Divider()
        Button("Open Title", action: open)
        Divider()
        Button(download.state == .done ? "Delete Download" : "Cancel Download", role: .destructive) {
            ChapterDownloadEngine.perform(.delete, [item.id])
        }
    }

    private func move(by offset: Int) {
        if let order = group.order(moving: item.id, by: offset) { ChapterDownloadEngine.reorder(order) }
    }
}

/// Drag an unfinished chapter onto another of the same title to take its place in line.
private struct Reorderable: ViewModifier {
    let item: DownloadQueueItem
    let group: DownloadQueueGroup
    @Binding var isTargeted: Bool

    func body(content: Content) -> some View {
        if item.download.state == .done {
            content
        } else {
            content
                .draggable(String(item.id))
                .dropDestination(for: String.self) { dropped, _ in
                    guard let id = dropped.first.flatMap { Int64($0) },
                          let order = group.order(moving: id, onto: item.id)
                    else { return false }
                    ChapterDownloadEngine.reorder(order)
                    return true
                } isTargeted: { isTargeted = $0 }
        }
    }
}

/// A title on the Downloaded list: cover, title, chapters and space, and Delete.
private struct DownloadedTitleRow: View {
    let title: DownloadedTitle
    let open: () -> Void
    let delete: () -> Void

    @State private var isHovered = false

    private var caption: String {
        let chapters = title.chapterCount == 1 ? "1 chapter" : "\(title.chapterCount.formatted()) chapters"
        return "\(chapters) · \(SourceRegistry.name(of: title.sourceID))"
    }

    var body: some View {
        HStack(spacing: 14) {
            CoverImage(url: title.coverURL, sourceID: title.sourceID)
                .frame(width: 36, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(title.title)
                    .yomiText(YomiTheme.labelXl)
                    .foregroundStyle(YomiTheme.Palette.text1.color)
                    .lineLimit(1)
                Text(caption)
                    .yomiText(YomiTheme.labelSm)
                    .foregroundStyle(YomiTheme.Palette.text2.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Text(title.bytes.formatted(.byteCount(style: .file)))
                .font(Font(YomiTheme.nsFont(.mono, size: 11, weight: 400)))
                .foregroundStyle(YomiTheme.Palette.text2.color)
            Button(role: .destructive, action: delete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.glass)
            .help("Delete Downloads…")
            .accessibilityLabel("Delete downloads of \(title.title)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: YomiTheme.Radius.md)
                .fill(isHovered ? YomiTheme.Palette.signalSubtle.color : .clear)
        }
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: YomiTheme.Radius.md))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: open)
        .contextMenu {
            Button("Open Title", action: open)
            Divider()
            Button("Delete Downloads…", role: .destructive, action: delete)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
        .accessibilityAction(named: "Delete Downloads", delete)
    }
}
