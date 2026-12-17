import SwiftUI
import YomiCore

/// The native Settings window (⌘,). Tabs are filled in by later steps.
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", image: YomiIcon.settings.rawValue) {
                Form {
                    LabeledContent("Engine", value: YomiCore.version)
                }
                .formStyle(.grouped)
            }
        }
        .frame(width: 520, height: 320)
    }
}
