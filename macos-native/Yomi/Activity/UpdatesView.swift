import os
import SwiftUI
import YomiCore

private let updatesLog = Logger(subsystem: "com.comiccenter.yomi.mac", category: "updates")

/// The Updates section: new chapters of library titles, newest first, grouped by the day a
/// refresh found them. Update Library (toolbar, ⌘⇧R) refreshes every title; the list follows
/// the database live, so chapters appear while it runs.
struct UpdatesView: View {
    let database: AppDatabase
    /// The toolbar search; titles containing it are shown.
    var search = ""
    /// Pushes a title's page.
    let onOpen: (TitleRoute) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    /// Nil until the first read finishes, so the empty state does not flash.
    @State private var sections: [DaySection<NewChapterItem>]?
    @State private var isShowingFailures = false
    @State private var failure: String?

    var body: some View {
        // The VStack always exists, so the observation starts even before there are rows.
        VStack(spacing: 0) {
            if let report = model.libraryUpdate, !model.isUpdatingLibrary, report.hasProblems {
                LibraryUpdateBanner(report: report) { isShowingFailures = true }
            }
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
        }
        .background(YomiTheme.Palette.canvas.color)
        .task(id: search) { await observe() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                LibraryUpdateButton()
            }
        }
        .sheet(isPresented: $isShowingFailures) {
            if let report = model.libraryUpdate {
                LibraryUpdateReportSheet(report: report)
            }
        }
        .alert("Couldn’t change the chapter", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func observe() async {
        do {
            for try await items in database.newChapters(search: search) {
                sections = DaySection.byDay(items) { $0.chapter.dateFetched }
            }
        } catch is CancellationError {
        } catch {
            updatesLog.error("Updates observation failed: \(error.localizedDescription, privacy: .public)")
            sections = sections ?? []
        }
    }

    private func row(_ item: NewChapterItem) -> some View {
        ChapterActivityRow(
            manga: item.manga, chapter: item.chapter, time: item.chapter.dateFetched, isDimmed: item.chapter.isRead
        ) { openTitle(item) }
            .overlay(alignment: .leading) {
                // The unread dot, as in the title's chapter list.
                if !item.chapter.isRead {
                    Circle().fill(YomiTheme.Palette.unread.color).frame(width: 6, height: 6).offset(x: -4)
                }
            }
            .onTapGesture { read(item) }
            .contextMenu {
                Button("Read") { read(item) }
                Button("Open Title") { openTitle(item) }
                Divider()
                Button(item.chapter.isRead ? "Mark as Unread" : "Mark as Read") { toggleRead(item) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.manga.title), \(item.chapter.readerTitle)")
            .accessibilityValue(item.chapter.isRead ? "Read" : "Unread")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default) { read(item) }
            .accessibilityAction(named: "Open Title") { openTitle(item) }
            .accessibilityAction(named: item.chapter.isRead ? "Mark as Unread" : "Mark as Read") { toggleRead(item) }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !search.trimmingCharacters(in: .whitespaces).isEmpty {
            EmptyStateView(icon: .search, title: "No chapters match", message: "Try another title.")
        } else {
            EmptyStateView(
                icon: .bell, title: "No new chapters",
                message: "New chapters of titles in your library appear here after Update Library."
            ) {
                Button("Update Library") { model.updateLibrary() }
                    .buttonStyle(.glass)
                    .disabled(model.isUpdatingLibrary || model.libraryCount == 0)
            }
        }
    }

    // MARK: Actions

    private func read(_ item: NewChapterItem) {
        guard let mangaID = item.manga.id else { return }
        openWindow(id: "reader", value: ReaderRoute(mangaID: mangaID, chapterID: item.chapter.id))
    }

    private func openTitle(_ item: NewChapterItem) {
        guard let mangaID = item.manga.id else { return }
        onOpen(TitleRoute(id: mangaID, title: item.manga.title))
    }

    private func toggleRead(_ item: NewChapterItem) {
        Task {
            do {
                try await database.setRead(!item.chapter.isRead, chapterIDs: [item.id])
            } catch {
                updatesLog.error("Mark as read failed: \(error.localizedDescription, privacy: .public)")
                failure = error.localizedDescription
            }
        }
    }
}

extension LibraryUpdateProgress {
    /// Titles failed or were left out: worth a look.
    var hasProblems: Bool { !failures.isEmpty || skipped > 0 }
}
