import SwiftUI
import YomiCore

/// The list filter. Downloads arrive in a later step, so Downloaded cannot be chosen yet.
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
        page.chapters(unreadOnly: filter == .unread, newestFirst: newestFirst)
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
            Picker("Filter", selection: filterBinding) {
                Text("All").tag(ChapterListFilter.all)
                Text("Unread").tag(ChapterListFilter.unread)
                Text("Downloaded").tag(ChapterListFilter.downloaded)
                    .selectionDisabled()
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Downloaded: coming soon")
            Button { newestFirst.toggle() } label: {
                Label(newestFirst ? "Newest First" : "Oldest First",
                      systemImage: newestFirst ? "arrow.down" : "arrow.up")
            }
            .buttonStyle(.glass)
            .help("Sort Chapters")
        }
    }

    /// Ignores Downloaded, in case the segment can still be clicked.
    private var filterBinding: Binding<ChapterListFilter> {
        Binding(get: { filter }, set: { if $0 != .downloaded { filter = $0 } })
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(chapters, id: \.sourceChapterID) { chapter in
                ChapterRow(chapter: chapter)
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
                Text(filter == .unread ? "No unread chapters" : "No chapters yet")
                    .yomiText(YomiTheme.bodyS)
                    .foregroundStyle(YomiTheme.Palette.text3.color)
            }
        }
        .frame(maxHeight: .infinity)
        .glassEffect(
            .regular.tint(YomiTheme.Palette.glassFillStrong.color),
            in: RoundedRectangle(cornerRadius: YomiTheme.Radius.md, style: .continuous))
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
            // TEMPORARY (downloads step 1): step 2's title screen controls replace this.
            Divider()
            Button(keys.count == 1 ? "Download Chapter" : "Download \(keys.count) Chapters") {
                ChapterDownloadEngine.enqueue(marked.compactMap(\.id))
            }
        }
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

/// One chapter (.g-ch): unread dot, number, title over a caption, and the status icon.
private struct ChapterRow: View {
    let chapter: ChapterRecord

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
        }
        .padding(.vertical, 4)
        .opacity(chapter.isRead || chapter.isRemoved ? 0.55 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(chapter.numberText.map { "Chapter \($0), \(title)" } ?? title)
        .accessibilityValue([state, caption].filter { !$0.isEmpty }.joined(separator: ", "))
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
