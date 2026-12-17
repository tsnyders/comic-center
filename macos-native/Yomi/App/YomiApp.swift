import SwiftUI

@main
struct YomiApp: App {
    var body: some Scene {
        // One library window; closing it keeps the app running, the Window menu reopens it.
        Window("Yomi", id: "main") {
            RootView()
        }
        .defaultSize(width: 1120, height: 720)
        .windowResizability(.contentMinSize)

        // Native Settings window: ⌘, opens it.
        Settings {
            SettingsView()
        }
    }
}
