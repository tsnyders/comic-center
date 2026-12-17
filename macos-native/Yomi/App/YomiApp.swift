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
        .commands {
            CommandGroup(after: .importExport) {
                ImportBackupCommand(model: model)
            }
            ChapterCommands()
        }

        // Native Settings window: ⌘, opens it.
        Settings {
            SettingsView()
        }
    }
}

/// File > Import Android Backup… (⌘⇧I). Brings the main window forward first,
/// since the file picker and the import sheets belong to it.
private struct ImportBackupCommand: View {
    @Environment(\.openWindow) private var openWindow
    let model: AppModel

    var body: some View {
        Button("Import Android Backup…") {
            openWindow(id: "main")
            model.chooseBackup()
        }
        .keyboardShortcut("i", modifiers: [.command, .shift])
        .disabled(!model.canImport)
    }
}
