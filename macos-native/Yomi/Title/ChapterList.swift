import SwiftUI
import YomiCore

/// The list filter. Downloaded shows finished downloads.
enum ChapterListFilter: Hashable {
    case all, unread, downloaded
}

/// "Chapters" with the filter and sort, over the chapter list in a strong-glass panel.
/// The list is a native List (NSTableView): lazy rows, Shift and ⌘ multiple selection,
/// the context menu, and Return or a double-click to open.
struct ChapterSection: View {
    let page: TitleDetailPage
    let detail: TitleDetailModel
    let read: (ChapterRecord) -> Void

    /// One setting for every title, like the library's sort.
    @AppStorage("chapterSortNewestFirst") private var newestFirst = true
    @State private var filter = ChapterListFilter.all
    /// Keyed by sourceChapterID, which is unique per title and stable across refreshes.
    @State private var selection: Set<String> = []

    private var chapters: [ChapterRecord] {
        let shown = page.chapters(unreadOnly: filter == .unread, newestFirst: newestFirst)
        guard filter == .downloaded else { return shown }
        return shown.filter { download($0)?.state == .done }
    }

    private func download(_ chapter: ChapterRecord) -> ChapterDownloadRecord? {
        chapter.id.flatMap { detail.downloads[$0] }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            list
        }
        .onChange(of: filter) { selection = [] }
        .focusedSceneValue(\.chapterActions, actions)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Chapters")
                .yomiText(YomiTheme.title)
                .foregroundStyle(YomiTheme.Palette.text1.color)
            Spacer(minLength: 8)
            Picker("Filter", selection: $filter) {
                Text("All").tag(ChapterListFilter.all)
                Text("Unread").tag(ChapterListFilter.unread)
                Text("Downloaded").tag(ChapterListFilter.downloaded)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button { newestFirst.toggle() } label: {
                Label(newestFirst ? "Newest First" : "Oldest First",
                      systemImage: newestFirst ? "arrow.down" : "arrow.up")
            }
            .buttonStyle(.glass)
            .help("Sort Chapters")
        }
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(chapters, id: \.sourceChapterID) { chapter in
                ChapterRow(chapter: chapter, download: download(chapter))
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: String.self) { keys in
            menu(keys)
        } primaryAction: { keys in
            open(keys)
        }
        .overlay {
            if chapters.isEmpty {
                Text(emptyText)
                    .yomiText(YomiTheme.bodyS)
                    .foregroundStyle(YomiTheme.Palette.text3.color)
            }
        }
        .frame(maxHeight: .infinity)
        .glassEffect(
            .regular.tint(YomiTheme.Palette.glassFillStrong.color),
            in: RoundedRectangle(cornerRadius: YomiTheme.Radius.md, style: .continuous))
    }

    private var emptyText: String {
        switch filter {
        case .all: "No chapters yet"
        case .unread: "No unread chapters"
        case .downloaded: "No downloaded chapters"
        }
    }

    @ViewBuilder
    private func menu(_ keys: Set<String>) -> some View {
        if !keys.isEmpty {
            let marked = page.chapters.filter { keys.contains($0.sourceChapterID) }
            Button("Open") { open(keys) }
                .disabled(keys.count != 1)
            Divider()
            Button("Mark as Read") { detail.setRead(true, chapters: keys) }
                .disabled(marked.allSatisfy(\.isRead))
            Button("Mark as Unread") { detail.setRead(false, chapters: keys) }
                .disabled(!marked.contains { $0.isRead || $0.lastPageRead > 0 })
            Button("Mark Previous as Read") { markPrevious(keys) }
                .disabled(keys.count != 1)
            Divider()
            downloadItems(keys)
        }
    }

    /// Only the items that fit the selected rows' download states; each acts on the rows it fits.
    @ViewBuilder
    private func downloadItems(_ keys: Set<String>) -> some View {
        let ids = detail.chapterIDs(keys)
        let fresh = matching(ids) { $0 == nil }
        let running = matching(ids) { $0 == .queued || $0 == .downloading }
        let paused = matching(ids) { $0 == .paused }
        let failed = matching(ids) { $0 == .failed }
        let unfinished = matching(ids) { $0 != nil && $0 != .done }
        let finished = matching(ids) { $0 == .done }
        if !fresh.isEmpty {
            Button(Self.label("Download", fresh.count)) { ChapterDownloadEngine.perform(.download, fresh) }
        }
        if !running.isEmpty {
            Button(Self.label("Pause", running.count)) { ChapterDownloadEngine.perform(.pause, running) }
        }
        if !paused.isEmpty {
            Button(Self.label("Resume", paused.count)) { ChapterDownloadEngine.perform(.resume, paused) }
        }
        let checks = failed.filter { detail.downloads[$0]?.error == SiteCheckRequired.message }
        if let first = checks.first {
            let sourceID = page.manga.sourceID
            VerifyInBrowserButton(url: { await ChapterDownloadEngine.siteCheckURL(chapterID: first, sourceID: sourceID) }) {
                ChapterDownloadEngine.perform(.retry, checks)
            }
        }
        if !failed.isEmpty {
            Button(Self.label("Retry", failed.count)) { ChapterDownloadEngine.perform(.retry, failed) }
        }
        if !unfinished.isEmpty {
            Button(Self.label("Cancel", unfinished.count)) { ChapterDownloadEngine.perform(.delete, unfinished) }
        }
        if !finished.isEmpty {
            Button(finished.count == 1 ? "Delete Download" : "Delete \(finished.count) Downloads", role: .destructive) {
                ChapterDownloadEngine.perform(.delete, finished)
            }
        }
    }

    private func matching(_ ids: [Int64], _ fits: (ChapterDownloadRecord.State?) -> Bool) -> [Int64] {
        ids.filter { fits(detail.downloads[$0]?.state) }
    }

    /// "Pause", or "Pause 3 Chapters" for several.
    private static func label(_ verb: String, _ count: Int) -> String {
        count == 1 ? verb : "\(verb) \(count) Chapters"
    }

    private func open(_ keys: Set<String>) {
        guard keys.count == 1, let key = keys.first, let chapter = detail.chapter(key) else { return }
        read(chapter)
    }

    private func markPrevious(_ keys: Set<String>) {
        guard keys.count == 1, let key = keys.first else { return }
        detail.markPreviousRead(before: key)
    }

    /// The Chapter menu's actions on the current selection.
    private var actions: ChapterActions {
        let keys = selection
        return ChapterActions(
            count: keys.count,
            open: { open(keys) },
            setRead: { detail.setRead($0, chapters: keys) },
            markPreviousRead: { markPrevious(keys) })
    }
}

/// One chapter (.g-ch): unread dot, number, title over a caption, the status icon and the
/// download indicator.
private struct ChapterRow: View {
    let chapter: ChapterRecord
    let download: ChapterDownloadRecord?
    @State private var isHovered = false

    private var title: String {
        if !chapter.title.isEmpty { return chapter.title }
        return chapter.numberText.map { "Chapter \($0)" } ?? "Chapter"
    }

    /// "Asura Scans · 3 days ago · Page 5 of 40"
    private var caption: String {
        var parts: [String] = []
        if chapter.isRemoved { parts.append("Removed from source") }
        if let scanlator = chapter.scanlator, !scanlator.isEmpty { parts.append(scanlator) }
        if let date = chapter.uploadDate { parts.append(date.formatted(.relative(presentation: .named))) }
        if let progress = chapter.progressText { parts.append(progress) }
        return parts.joined(separator: " · ")
    }

    private var state: String {
        if chapter.isRead { return "Read" }
        return chapter.progressText == nil ? "Unread" : "In progress"
    }

    var body: some View {
        HStack(spacing: 12) {
            dot
            Text(chapter.numberText ?? "–")
                .font(Font(YomiTheme.nsFont(.mono, size: 12, weight: 400)))
                .foregroundStyle(YomiTheme.Palette.text2.color)
                .frame(width: 52, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .yomiText(YomiTheme.label)
                    .foregroundStyle(YomiTheme.Palette.text1.color)
                    .lineLimit(1)
                if !caption.isEmpty {
                    Text(caption)
                        .yomiText(YomiTheme.caption)
                        .foregroundStyle(YomiTheme.Palette.text3.color)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            statusIcon
            ChapterDownloadIndicator(chapterID: chapter.id, download: download, showsIdle: isHovered)
        }
        .padding(.vertical, 4)
        .opacity(chapter.isRead || chapter.isRemoved ? 0.55 : 1)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chapter.numberText.map { "Chapter \($0), \(title)" } ?? title)
        .accessibilityValue(
            [state, ChapterDownloadIndicator.describe(download), caption].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAction(named: ChapterDownloadIndicator.actionTitle(download) ?? "Downloaded") {
            if let id = chapter.id, let action = ChapterDownloadIndicator.action(for: download) {
                ChapterDownloadEngine.perform(action, [id])
            }
        }
    }

    @ViewBuilder
    private var dot: some View {
        if chapter.isRead {
            Circle()
                .strokeBorder(YomiTheme.Palette.text4.color, lineWidth: 1.5)
                .frame(width: 8, height: 8)
        } else {
            Circle()
                .fill(YomiTheme.Palette.unread.color)
                .frame(width: 8, height: 8)
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        if chapter.isRead {
            Image(YomiIcon.check)
                .resizable()
                .frame(width: 14, height: 14)
                .foregroundStyle(YomiTheme.Palette.downloaded.color)
        } else if chapter.progressText != nil {
            Image(YomiIcon.clock)
                .resizable()
                .frame(width: 14, height: 14)
                .foregroundStyle(YomiTheme.Palette.signal.color)
        }
    }
}

/// The row's download state, and a click acts on it: nothing (a download arrow on hover),
/// queued (dimmed arrow in a dashed ring), downloading (a spinner until the page count is
/// known, then a ring filling page by page), paused, failed (warning; the tooltip has the
/// error) or done (a filled downloaded mark).
struct ChapterDownloadIndicator: View {
    let chapterID: Int64?
    let download: ChapterDownloadRecord?
    /// The row is hovered: show the download arrow on a chapter not yet downloaded.
    let showsIdle: Bool
    @State private var isHovered = false

    static func action(for download: ChapterDownloadRecord?) -> ChapterDownloadEngine.Action? {
        switch download?.state {
        case nil: .download
        case .queued, .downloading: .pause
        case .paused: .resume
        case .failed: .retry
        case .done: nil
        }
    }

    static func actionTitle(_ download: ChapterDownloadRecord?) -> String? {
        switch action(for: download) {
        case .download: "Download"
        case .pause: "Pause Download"
        case .resume: "Resume Download"
        case .retry: "Retry Download"
        case .delete, nil: nil
        }
    }

    /// For VoiceOver and the tooltip.
    static func describe(_ download: ChapterDownloadRecord?) -> String {
        guard let download else { return "" }
        switch download.state {
        case .queued: return "Download queued"
        case .downloading:
            return download.pagesTotal > 0
                ? "Downloading page \(download.pagesDone) of \(download.pagesTotal)" : "Download starting"
        case .paused: return "Download paused"
        case .failed: return "Download failed: \(download.error ?? "unknown error")"
        case .done: return "Downloaded"
        }
    }

    private var help: String {
        let state = Self.describe(download)
        guard let title = Self.actionTitle(download) else { return state }
        return state.isEmpty ? title : "\(state). Click to \(title.lowercased())."
    }

    var body: some View {
        if download == nil, !showsIdle {
            // Keeps the row's layout while nothing is shown.
            Color.clear
                .frame(width: 24, height: 24)
        } else {
            Button {
                if let chapterID, let action = Self.action(for: download) {
                    ChapterDownloadEngine.perform(action, [chapterID])
                }
            } label: {
                glyph
                    .frame(width: 16, height: 16)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .background {
                // Glass only under the pointer: a lens in every row would be heavy.
                if isHovered, Self.action(for: download) != nil {
                    Color.clear.glassEffect(.regular.interactive(), in: Circle())
                }
            }
            .onHover { isHovered = $0 }
            .help(help)
            .animation(.linear(duration: 0.2), value: download?.progress)
        }
    }

    @ViewBuilder
    private var glyph: some View {
        switch download?.state {
        case nil:
            Image(YomiIcon.download)
                .resizable()
                .frame(width: 13, height: 13)
                .foregroundStyle(YomiTheme.Palette.text2.color)
        case .queued:
            ZStack {
                Circle()
                    .stroke(YomiTheme.Palette.text4.color, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
                Image(YomiIcon.download)
                    .resizable()
                    .frame(width: 9, height: 9)
                    .foregroundStyle(YomiTheme.Palette.text3.color)
            }
        case .downloading:
            if let download, download.pagesTotal > 0 {
                ring(download.progress, color: YomiTheme.Palette.signal.color)
            } else {
                ProgressView()
                    .controlSize(.mini)
            }
        case .paused:
            ZStack {
                ring(download?.progress ?? 0, color: YomiTheme.Palette.text3.color)
                HStack(spacing: 2) {
                    Capsule().frame(width: 2, height: 6)
                    Capsule().frame(width: 2, height: 6)
                }
                .foregroundStyle(YomiTheme.Palette.text2.color)
            }
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(YomiTheme.Palette.warning.color)
        case .done:
            ZStack {
                Circle().fill(YomiTheme.Palette.downloaded.color)
                Image(YomiIcon.download)
                    .resizable()
                    .frame(width: 9, height: 9)
                    .foregroundStyle(YomiTheme.Palette.canvas.color)
            }
        }
    }

    private func ring(_ progress: Double, color: Color) -> some View {
        ZStack {
            Circle()
                .stroke(YomiTheme.Palette.text4.color.opacity(0.5), lineWidth: 2)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}
