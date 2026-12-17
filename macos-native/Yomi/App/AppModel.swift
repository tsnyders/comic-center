import Foundation
import Observation
import YomiCore

/// App-wide state: the library database, opened once at launch.
/// Views get it from the environment: `@Environment(AppModel.self)`.
@MainActor @Observable
final class AppModel {
    private(set) var database: AppDatabase?
    /// Why the database could not be opened; the window shows it instead of the library.
    private(set) var openError: String?
    /// Titles in the library; refreshed after an import.
    private(set) var libraryCount = 0

    init() {
        openDatabase()
    }

    /// Opens (or creates) Application Support/Yomi/yomi.sqlite, inside the app's sandbox container.
    func openDatabase() {
        do {
            let folder = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appending(path: "Yomi", directoryHint: .isDirectory)
            let database = try AppDatabase.open(at: folder.appending(path: "yomi.sqlite", directoryHint: .notDirectory))
            self.database = database
            openError = nil
            refreshLibraryCount()
        } catch {
            database = nil
            openError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    func refreshLibraryCount() {
        libraryCount = (try? database?.libraryCount()) ?? 0
    }
}
