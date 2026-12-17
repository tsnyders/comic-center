import SwiftUI

@main
struct YomiApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .defaultSize(width: 1120, height: 720)

        // Native Settings window: ⌘, opens it.
        Settings {
            SettingsView()
        }
    }
}
