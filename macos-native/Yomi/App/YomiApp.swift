import SwiftUI

@main
struct YomiApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        // One library window; closing it keeps the app running, the Window menu reopens it.
        Window("Yomi", id: "main") {
            Group {
                if let error = model.openError {
                    DatabaseErrorView(message: error)
                } else {
                    RootView()
                }
            }
            .environment(model)
        }
        .defaultSize(width: 1120, height: 720)
        .windowResizability(.contentMinSize)

        // Native Settings window: ⌘, opens it.
        Settings {
            SettingsView()
        }
    }
}
