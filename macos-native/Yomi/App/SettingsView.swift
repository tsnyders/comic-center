import AppKit
import os
import SwiftUI
import YomiCore

let settingsLog = Logger(subsystem: "com.comiccenter.yomi.mac", category: "settings")

/// The Settings window (⌘,), after GlassMacSettings: the system icon tab strip (Liquid Glass
/// on macOS 26) over right-aligned "Label:" rows. The design's Appearance tab is left out:
/// the app has no theme, accent or density settings.
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", image: YomiIcon.settings.rawValue) { GeneralSettingsPane() }
            Tab("Reading", image: YomiIcon.book.rawValue) { ReadingSettingsPane() }
            Tab("Library", image: YomiIcon.folder.rawValue) { LibrarySettingsPane() }
            Tab("Downloads", image: YomiIcon.download.rawValue) { DownloadSettingsPane() }
            Tab("Sources", image: YomiIcon.cloud.rawValue) { SourcesSettingsPane() }
            Tab("Backups", image: YomiIcon.clock.rawValue) { BackupSettingsPane() }
        }
        .frame(width: 640)
    }
}

/// A settings page: the design's two columns, labels right-aligned before the controls.
struct SettingsPane<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form { content }
            .formStyle(.columns)
            .padding(.horizontal, 40)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
    }
}

/// The grey line under a control (.y-label-sm).
struct SettingsCaption: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .yomiText(YomiTheme.labelSm)
            .foregroundStyle(YomiTheme.Palette.text2.color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// General: the data the app keeps (backup import, caches, database) and About.
private struct GeneralSettingsPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var caches: CacheSizes?
    @State private var cacheError: String?

    var body: some View {
        SettingsPane {
            LabeledContent("Android backup:") {
                VStack(alignment: .leading, spacing: 4) {
                    Button("Import Android Backup…") {
                        openWindow(id: "main")
                        model.chooseBackup()
                    }
                    .disabled(!model.canImport)
                    SettingsCaption("Brings over your library, categories and reading progress.")
                }
            }
            LabeledContent("Cache:") { cacheControls }
            LabeledContent("Database:") { databaseControls }
            Divider()
            LabeledContent("Version:") {
                Text(Self.version).textSelection(.enabled)
            }
            LabeledContent("Engine:") {
                Text("YomiCore \(YomiCore.version)").textSelection(.enabled)
            }
        }
        .task { caches = await CacheSizes.measure() }
        .alert("Couldn’t clear the cache", isPresented: Binding(get: { cacheError != nil }, set: { if !$0 { cacheError = nil } })) {
            Button("OK") {}
        } message: {
            Text(cacheError ?? "")
        }
    }

    private var cacheControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(caches?.summary ?? "Measuring…")
                    .monospacedDigit()
                Button("Clear Cache", action: clearCache)
                    .disabled(caches?.total == 0)
            }
            SettingsCaption("Covers and pages download again when needed. Your library is not touched.")
        }
    }

    private var databaseControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Text(model.databaseURL?.lastPathComponent ?? "Not open")
                Button("Reveal in Finder") {
                    if let url = model.databaseURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
                .disabled(model.databaseURL == nil)
            }
            if let path = model.databaseURL?.deletingLastPathComponent().path(percentEncoded: false) {
                SettingsCaption((path as NSString).abbreviatingWithTildeInPath)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    private func clearCache() {
        do {
            try CoverPipeline.shared.removeAll()
            PageLoader.cache.removeAllCachedResponses()
            settingsLog.info("Cache cleared")
        } catch {
            settingsLog.error("Clear Cache failed: \(error.localizedDescription, privacy: .public)")
            cacheError = error.localizedDescription
        }
        Task { caches = await CacheSizes.measure() }
    }

    /// "1.0 (7)" from the bundle.
    private static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "—"
        let build = info["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }
}

/// How much the cover and page caches hold on disk.
struct CacheSizes: Sendable {
    var covers: Int
    var pages: Int

    var total: Int { covers + pages }

    var summary: String {
        let style = ByteCountFormatStyle(style: .file)
        return "Covers \(Int64(covers).formatted(style)) · Pages \(Int64(pages).formatted(style))"
    }

    /// Walks the cover folder off the main actor.
    @concurrent
    static func measure() async -> CacheSizes {
        CacheSizes(covers: CoverPipeline.shared.diskUsage(), pages: PageLoader.cache.currentDiskUsage)
    }
}
