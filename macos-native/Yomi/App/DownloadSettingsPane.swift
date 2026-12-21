import AppKit
import SwiftUI
import YomiCore

/// Downloads: automatic downloads after Update Library, delete after reading, how many
/// chapters download at once, and the space downloads take.
struct DownloadSettingsPane: View {
    @Environment(AppModel.self) private var model
    @AppStorage(YomiSettings.autoDownloadNewKey) private var autoDownloadNew = false
    @AppStorage(YomiSettings.deleteAfterReadKey) private var deleteAfterRead = false
    @AppStorage(YomiSettings.chaptersAtOnceKey) private var chaptersAtOnce = 1
    /// Nil until the first read.
    @State private var usage: Usage?
    @State private var confirmsDeleteAll = false
    @State private var deleteError: String?

    var body: some View {
        SettingsPane {
            LabeledContent("New chapters:") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Download new chapters automatically", isOn: $autoDownloadNew)
                    SettingsCaption("After Update Library, the new chapters of titles in your library go in line.")
                }
            }
            LabeledContent("After reading:") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Delete chapters after reading", isOn: $deleteAfterRead)
                    SettingsCaption("When you finish a chapter, its download goes once you move on or close the reader.")
                }
            }
            LabeledContent("Chapters at once:") {
                Stepper(value: $chaptersAtOnce, in: YomiSettings.chaptersAtOnceRange) {
                    Text(chaptersAtOnce, format: .number).monospacedDigit()
                }
                .accessibilityLabel("Chapters downloading at once")
                .accessibilityValue("\(chaptersAtOnce)")
            }
            Divider()
            LabeledContent("Space used:") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        Text(usageText).monospacedDigit()
                        Button("Show in Finder", action: showInFinder)
                    }
                    SettingsCaption(
                        (ChapterDownloadEngine.files.root.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            LabeledContent("") {
                Button("Delete All Downloads…", role: .destructive) { confirmsDeleteAll = true }
                    .disabled(usage?.isEmpty ?? true)
            }
        }
        .onChange(of: chaptersAtOnce) { _, count in ChapterDownloadEngine.setChaptersAtOnce(count) }
        .task(id: model.database.map { ObjectIdentifier($0) }) { await observeUsage() }
        .confirmationDialog("Delete all downloads?", isPresented: $confirmsDeleteAll) {
            Button("Delete All Downloads", role: .destructive, action: deleteAll)
        } message: {
            Text("The queue stops and every downloaded page is deleted. Chapters read online again.")
        }
        .alert("Couldn’t delete the downloads", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button("OK") {}
        } message: {
            Text(deleteError ?? "")
        }
    }

    /// The total on disk and the finished chapter count; empty when there is nothing to delete.
    private struct Usage {
        var bytes: Int64
        var chapters: Int
        var isEmpty: Bool
    }

    private var usageText: String {
        guard let usage else { return "Measuring…" }
        let size = usage.bytes.formatted(ByteCountFormatStyle(style: .file))
        return "\(size) · \(usage.chapters) \(usage.chapters == 1 ? "chapter" : "chapters")"
    }

    private func observeUsage() async {
        guard let database = model.database else { return }
        do {
            for try await overview in database.downloadsOverview() {
                let chapters = overview.titles.reduce(0) { (sum: Int, title: DownloadedTitle) in sum + title.chapterCount }
                usage = Usage(
                    bytes: overview.totalBytes, chapters: chapters,
                    isEmpty: overview.queue.isEmpty && overview.titles.isEmpty && overview.totalBytes == 0)
            }
        } catch {
            settingsLog.error("Downloads observation failed: \(String(describing: error), privacy: .public)")
        }
    }

    private func showInFinder() {
        let root = ChapterDownloadEngine.files.root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        NSWorkspace.shared.open(root)
    }

    private func deleteAll() {
        Task {
            do {
                try await ChapterDownloadEngine.deleteAll()
            } catch {
                settingsLog.error("Delete All Downloads failed: \(String(describing: error), privacy: .public)")
                deleteError = error.localizedDescription
            }
        }
    }
}
