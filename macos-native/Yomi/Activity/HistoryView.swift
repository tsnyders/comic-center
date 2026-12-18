import os
import SwiftUI
import YomiCore

private let historyLog = Logger(subsystem: "com.comiccenter.yomi.mac", category: "history")

/// The History section: chapters read, newest first, grouped by day. The list follows the
/// database live, so a chapter opened in the reader moves to the top at once.
struct HistoryView: View {
    let database: AppDatabase
    /// The toolbar search; titles containing it are shown.
    var search = ""
    /// Pushes a title's page.
    let onOpen: (TitleRoute) -> Void

    @Environment(\.openWindow) private var openWindow
    /// Nil until the first read finishes, so the empty state does not flash.
    @State private var sections: [DaySection<HistoryItem>]?
    @State private var isConfirmingClear = false
    @State private var failure: String?

    var body: some View {
        // The ZStack always exists, so the observation starts even before there are rows.
        ZStack {
            if let sections {
                if sections.isEmpty {
                    emptyState
                } else {
                    DaySectionList(sections: sections) { row($0) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(YomiTheme.Palette.canvas.color)
        .task(id: search) { await observe() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Clear History…", role: .destructive) { isConfirmingClear = true }
                    .disabled(sections?.isEmpty ?? true)
                    .help("Clear History…")
            }
        }
        .confirmationDialog("Clear your reading history?", isPresented: $isConfirmingClear) {
            Button("Clear History", role: .destructive, action: clear)
        } message: {
            Text("Chapters stay read and titles keep their place; only this list is emptied.")
        }
        .alert("Couldn’t change History", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func observe() async {
        do {
            for try await items in database.historyItems(search: search) {
                sections = DaySection.byDay(items) { $0.chapter.readAt }
            }
        } catch is CancellationError {
        } catch {
            historyLog.error("History observation failed: \(error.localizedDescription, privacy: .public)")
            sections = sections ?? []
        }
    }

    private func row(_ item: HistoryItem) -> some View {
        ChapterActivityRow(manga: item.manga, chapter: item.chapter, time: item.chapter.readAt) { openTitle(item) }
            .onTapGesture { resume(item) }
            .contextMenu {
                Button("Resume") { resume(item) }
                Button("Open Title") { openTitle(item) }
                Divider()
                Button("Remove from History", role: .destructive) { remove(item) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.manga.title), \(item.chapter.readerTitle)")
            .accessibilityValue(item.chapter.readAt?.formatted(date: .abbreviated, time: .shortened) ?? "")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { resume(item) }
            .accessibilityAction(named: "Open Title") { openTitle(item) }
            .accessibilityAction(named: "Remove from History") { remove(item) }
    }

    @ViewBuilder
    private var emptyState: some View {
        if search.trimmingCharacters(in: .whitespaces).isEmpty {
            EmptyStateView(
                icon: .clock, title: "Nothing read yet",
                message: "Chapters you open are listed here, newest first.")
        } else {
            EmptyStateView(icon: .search, title: "No chapters match", message: "Try another title.")
        }
    }

    // MARK: Actions

    /// Opens the reader on the chapter, at the page it was left on.
    private func resume(_ item: HistoryItem) {
        guard let mangaID = item.manga.id else { return }
        openWindow(id: "reader", value: ReaderRoute(mangaID: mangaID, chapterID: item.chapter.id))
    }

    private func openTitle(_ item: HistoryItem) {
        guard let mangaID = item.manga.id else { return }
        onOpen(TitleRoute(id: mangaID, title: item.manga.title))
    }

    private func remove(_ item: HistoryItem) {
        Task {
            do {
                try await database.removeFromHistory(chapterID: item.id)
            } catch {
                historyLog.error("Remove from History failed: \(error.localizedDescription, privacy: .public)")
                failure = error.localizedDescription
            }
        }
    }

    private func clear() {
        Task {
            do {
                try await database.clearHistory()
                historyLog.info("History cleared")
            } catch {
                historyLog.error("Clear History failed: \(error.localizedDescription, privacy: .public)")
                failure = error.localizedDescription
            }
        }
    }
}
