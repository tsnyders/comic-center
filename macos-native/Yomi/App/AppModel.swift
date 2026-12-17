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

    /// The Android backup import: file picker, then passphrase, progress and result sheets.
    private(set) var importFlow = BackupImportFlow()
    var isChoosingBackup = false
    var canImport: Bool { database != nil && !importFlow.isPresenting }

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

    // MARK: Android backup import

    func chooseBackup() {
        if canImport { isChoosingBackup = true }
    }

    /// The file importer's result: read the file through its security scope, then import.
    func backupChosen(_ result: Result<URL, any Error>) {
        switch result {
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled { importFlow.fileFailed(error) }
        case .success(let url):
            Task {
                switch await Self.read(url) {
                case .success(let file):
                    if let job = importFlow.fileLoaded(file) { run(job) }
                case .failure(let error):
                    importFlow.fileFailed(error)
                }
            }
        }
    }

    func submitPassphrase(_ passphrase: String) {
        if let job = importFlow.passphraseEntered(passphrase) { run(job) }
    }

    func dismissImport() {
        importFlow.dismiss()
    }

    private func run(_ job: BackupImportFlow.Job) {
        guard let database else { return }
        Task {
            // Job.run is @concurrent: the import runs off the main actor.
            importFlow.finished(await job.run(on: database))
            refreshLibraryCount()
        }
    }

    /// Reads a user-picked file off the main actor. The sandbox only allows it inside the
    /// URL's security scope (entitlement com.apple.security.files.user-selected.read-write).
    @concurrent
    nonisolated private static func read(_ url: URL) async -> Result<Data, any Error> {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return Result { try Data(contentsOf: url) }
    }
}
