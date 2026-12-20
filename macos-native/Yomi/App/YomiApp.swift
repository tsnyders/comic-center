import SwiftUI
import YomiCore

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
                BackUpNowCommand(model: model)
            }
            CommandGroup(after: .newItem) {
                UpdateLibraryCommand(model: model)
            }
            ChapterCommands()
            ReaderCommands()
        }

        // Reader windows, one per chapter route; the title bar hides behind the glass chrome.
        WindowGroup("Reader", id: "reader", for: ReaderRoute.self) { $route in
            ReaderWindow(route: $route)
                .environment(model)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 980, height: 860)

        // Native Settings window: ⌘, opens it.
        Settings {
            SettingsView()
                .environment(model)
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

/// File > Back Up Now: writes a backup the Android app restores and shows it in Finder.
/// Brings the main window forward first, since a failure alert belongs to it.
private struct BackUpNowCommand: View {
    @Environment(\.openWindow) private var openWindow
    let model: AppModel

    var body: some View {
        Button(model.isUploadingBackup ? "Uploading Backup…" : "Back Up Now") {
            openWindow(id: "main")
            model.backUpNow()
        }
        .disabled(model.database == nil || model.isBackingUp)
    }
}

/// File > Update Library (⌘⇧R): refreshes every library title and shows Updates.
private struct UpdateLibraryCommand: View {
    @Environment(\.openWindow) private var openWindow
    @AppStorage("selectedSection") private var section: AppSection = .library
    let model: AppModel

    var body: some View {
        Button("Update Library") {
            openWindow(id: "main")
            section = .updates
            model.updateLibrary()
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .disabled(model.database == nil || model.libraryCount == 0 || model.isUpdatingLibrary)
    }
}
