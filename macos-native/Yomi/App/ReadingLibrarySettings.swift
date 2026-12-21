import SwiftUI
import YomiCore

/// Reading: the defaults every title starts from.
struct ReadingSettingsPane: View {
    @AppStorage(YomiSettings.readingModeKey) private var readingMode = YomiSettings.autoReadingMode
    @AppStorage(YomiSettings.spreadsKey) private var usesSpreads = false
    @AppStorage(YomiSettings.pageScaleKey) private var pageScale = YomiSettings.defaultPageScale
    @AppStorage(YomiSettings.chromeHideDelayKey) private var hideDelay = YomiSettings.defaultChromeHideDelay

    var body: some View {
        SettingsPane {
            LabeledContent("Reading direction:") {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Reading direction", selection: $readingMode) {
                        Text("Source Default").tag(YomiSettings.autoReadingMode)
                        Divider()
                        ForEach(MangaRecord.ReadingMode.allCases, id: \.self) { mode in
                            Text(mode.menuTitle).tag(mode.rawValue)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    SettingsCaption("Source Default reads Asura Scans top to bottom and manga right to left. A title’s own Reading Direction wins.")
                }
            }
            LabeledContent("Pages:") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Two-page spread", isOn: $usesSpreads)
                    SettingsCaption("Shows facing pages side by side when reading left to right or right to left.")
                }
            }
            LabeledContent("Page scale:") {
                VStack(alignment: .leading, spacing: 4) {
                    Picker("Page scale", selection: $pageScale) {
                        ForEach(PageScale.allCases, id: \.self) { scale in
                            Text(scale.menuTitle).tag(scale)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                    SettingsCaption("How big a page is when reading left to right or right to left. The vertical strip always fits its width. Pinch or ⌘+ and ⌘− to zoom.")
                }
            }
            LabeledContent("Hide controls after:") {
                Picker("Hide controls after", selection: $hideDelay) {
                    Text("1.5 s").tag(1.5)
                    Text("2.5 s").tag(2.5)
                    Text("5 s").tag(5.0)
                    Text("Never").tag(0.0)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
        .onChange(of: readingMode) { settingsLog.info("Default reading direction: \(readingMode, privacy: .public)") }
    }
}

/// Library: the automatic Update Library check.
struct LibrarySettingsPane: View {
    @Environment(AppModel.self) private var model
    @AppStorage(YomiSettings.autoUpdateKey) private var autoUpdate = true
    @AppStorage(YomiSettings.autoUpdateHoursKey) private var hours = YomiSettings.defaultAutoUpdateHours
    @AppStorage(YomiSettings.skipMeteredKey) private var skipMetered = true
    @AppStorage(YomiSettings.lastLibraryUpdateKey) private var lastUpdate = 0.0

    var body: some View {
        SettingsPane {
            LabeledContent("Updates:") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Check for new chapters when Yomi opens", isOn: $autoUpdate)
                    Toggle("Not on metered networks", isOn: $skipMetered)
                        .disabled(!autoUpdate)
                    SettingsCaption("Skips the check on a phone hotspot or with Low Data Mode on.")
                }
            }
            LabeledContent("Check at most every:") {
                Picker("Check at most every", selection: $hours) {
                    Text("6 hours").tag(6)
                    Text("12 hours").tag(12)
                    Text("Day").tag(24)
                    Text("2 days").tag(48)
                    Text("Week").tag(168)
                }
                .labelsHidden()
                .fixedSize()
                .disabled(!autoUpdate)
            }
            Divider()
            LabeledContent("Last checked:") {
                HStack(spacing: 12) {
                    Text(lastUpdateText)
                    Button("Update Library Now", action: model.updateLibrary)
                        .disabled(model.isUpdatingLibrary || model.libraryCount == 0)
                }
            }
        }
        .onChange(of: autoUpdate) { settingsLog.info("Automatic update: \(autoUpdate, privacy: .public)") }
        .onChange(of: hours) { settingsLog.info("Automatic update every \(hours, privacy: .public) h") }
    }

    private var lastUpdateText: String {
        if model.isUpdatingLibrary { return "Updating…" }
        guard lastUpdate > 0 else { return "Never" }
        return Date(timeIntervalSince1970: lastUpdate).formatted(.relative(presentation: .named))
    }
}
