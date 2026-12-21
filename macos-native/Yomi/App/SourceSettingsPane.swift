import SwiftUI
import YomiCore

/// Sources: "Show 18+ sources" for Browse, then each source's own preferences (MangaDex
/// languages, content rating, data saver), stored per source in the library database, where the source reads them.
struct SourcesSettingsPane: View {
    @Environment(AppModel.self) private var model
    @AppStorage(YomiSettings.showsNSFWSourcesKey) private var showsNSFW = false

    var body: some View {
        SettingsPane {
            LabeledContent("Browse:") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Show 18+ sources", isOn: $showsNSFW)
                    SettingsCaption("Off hides adult sources from Browse. Titles in your library from them still open, update and download.")
                }
            }
            Divider()
            ForEach(Array(OnlineSources.registry.all.enumerated()), id: \.element.id) { index, source in
                if index > 0 { Divider() }
                SourcePreferencesSection(source: source, settings: SourceSettings(sourceID: source.id, database: model.database))
            }
        }
    }
}

/// One source: its name, then a row per preference.
private struct SourcePreferencesSection: View {
    let source: any MangaSource
    let settings: SourceSettings

    var body: some View {
        LabeledContent("\(source.name):") {
            if source.preferences.isEmpty {
                SettingsCaption("No settings")
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(source.preferences, id: \.key) { preference in
                        SourcePreferenceControl(preference: preference, settings: settings)
                    }
                }
            }
        }
    }
}

/// The control for one SourcePreference, saved as soon as it changes.
private struct SourcePreferenceControl: View {
    let preference: SourcePreference
    let settings: SourceSettings

    var body: some View {
        switch preference {
        case .toggle(let key, let title, let defaultValue):
            StoredPreference(key: key, settings: settings, initial: settings.bool(key, default: defaultValue)) {
                Toggle(title, isOn: $0)
            }
        case .text(let key, let title, let defaultValue):
            StoredPreference(key: key, settings: settings, initial: settings.string(key, default: defaultValue)) {
                TextField(title, text: $0).frame(maxWidth: 240)
            }
        case .select(let key, let title, let options, let values, let defaultValue):
            StoredPreference(key: key, settings: settings, initial: settings.string(key, default: defaultValue)) {
                Picker(title, selection: $0) {
                    ForEach(Array(zip(options, values)), id: \.1) { option, value in
                        Text(option).tag(value)
                    }
                }
                .fixedSize()
            }
        case .multiSelect(let key, let title, let options, let values, let defaultValue):
            StoredPreference(key: key, settings: settings, initial: settings.strings(key, default: defaultValue)) {
                MultiSelectPreference(title: title, options: options, values: values, selection: $0)
            }
        }
    }
}

/// Keeps one preference's value while its row is shown and writes each change to the database.
private struct StoredPreference<Value: Codable & Equatable, Control: View>: View {
    let key: String
    let settings: SourceSettings
    @ViewBuilder let control: (Binding<Value>) -> Control
    @State private var value: Value

    init(key: String, settings: SourceSettings, initial: Value, @ViewBuilder control: @escaping (Binding<Value>) -> Control) {
        self.key = key
        self.settings = settings
        self.control = control
        _value = State(initialValue: initial)
    }

    var body: some View {
        control($value)
            .onChange(of: value) { save() }
    }

    private func save() {
        do {
            try settings.set(key, value)
            settingsLog.info("\(settings.sourceID, privacy: .public).\(key, privacy: .public) saved")
        } catch {
            settingsLog.error("Saving \(settings.sourceID, privacy: .public).\(key, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// A multi-select preference as a grid of checkboxes under its title. At least one stays on,
/// so a source never searches with no language or rating.
private struct MultiSelectPreference: View {
    let title: String
    let options: [String]
    let values: [String]
    @Binding var selection: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 4) {
                ForEach(Array(zip(options, values)), id: \.1) { option, value in
                    Toggle(option, isOn: isOn(value))
                }
            }
        }
    }

    private func isOn(_ value: String) -> Binding<Bool> {
        Binding(
            get: { selection.contains(value) },
            set: { on in
                if on {
                    selection = values.filter { selection.contains($0) || $0 == value }
                } else if selection.count > 1 {
                    selection = selection.filter { $0 != value }
                }
            })
    }
}
