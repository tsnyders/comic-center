import AppKit
import Foundation
import Observation
import os
import YomiCore

private let updatesLog = Logger(subsystem: "com.comiccenter.yomi.mac", category: "updates")

/// App-wide state: the library database, opened once at launch.
/// Views get it from the environment: `@Environment(AppModel.self)`.
@MainActor @Observable
final class AppModel {
    private(set) var database: AppDatabase?
    /// Why the database could not be opened; the window shows it instead of the library.
    private(set) var openError: String?
    /// Where the database file is; Settings reveals it in Finder.
    private(set) var databaseURL: URL?
    /// Titles in the library; refreshed after an import.
    private(set) var libraryCount = 0

    /// The Android backup import: file picker, then passphrase, progress and result sheets.
    private(set) var importFlow = BackupImportFlow()
    var isChoosingBackup = false
    var canImport: Bool { database != nil && !importFlow.isPresenting }

    /// File > Back Up Now: running, and why the last one failed (the main window shows an alert).
    private(set) var isBackingUp = false
    /// The local backup is written and now going to Google Drive.
    private(set) var isUploadingBackup = false
    var backupError: String?
    /// How the Google Drive upload went; the main window shows it with Show in Finder.
    var backupNotice: BackupNotice?

    /// The Google Drive account backups go to (Settings › Backups).
    let drive: DriveConnection
    /// Reading progress shared with the Android app through the "Yomi Sync" folder.
    let readingSync: ReadingSync

    /// The running or last Update Library: progress, new chapters, skipped titles, failures.
    private(set) var libraryUpdate: LibraryUpdateProgress?
    private(set) var isUpdatingLibrary = false
    private var libraryUpdateTask: Task<Void, Never>?

    init() {
        YomiSettings.registerDefaults()
        let drive = DriveConnection()
        self.drive = drive
        readingSync = ReadingSync(drive: drive)
        openDatabase()
        readingSync.onMerged = { [weak self] in self?.refreshLibraryCount() }
    }

    /// Opens (or creates) Application Support/Yomi/yomi.sqlite, inside the app's sandbox container.
    func openDatabase() {
        do {
            let folder = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appending(path: "Yomi", directoryHint: .isDirectory)
            let url = folder.appending(path: "yomi.sqlite", directoryHint: .notDirectory)
            databaseURL = url
            let database = try AppDatabase.open(at: url)
            self.database = database
            OnlineSources.database = database
            ChapterDownloadEngine.start(database: database)
            readingSync.start(database: database)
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

    // MARK: Update Library

    /// Refreshes every library title from its source, three at a time (File > Update Library,
    /// ⌘⇧R). Updates lists what it finds as it goes.
    func updateLibrary() {
        guard let database, !isUpdatingLibrary else { return }
        isUpdatingLibrary = true
        libraryUpdate = LibraryUpdateProgress()
        updatesLog.info("Update Library started")
        libraryUpdateTask = Task {
            var last: LibraryUpdateProgress?
            let downloadNew = UserDefaults.standard.bool(forKey: YomiSettings.autoDownloadNewKey) ? ChapterDownloadEngine.queue : nil
            for await progress in database.updateLibrary(sources: OnlineSources.registry, downloadNew: downloadNew) {
                libraryUpdate = progress
                last = progress
            }
            isUpdatingLibrary = false
            libraryUpdateTask = nil
            guard let last, !Task.isCancelled else {
                updatesLog.info("Update Library stopped")
                return
            }
            YomiSettings.lastLibraryUpdate = Date()
            updatesLog.info(
                "Update Library finished: \(last.done, privacy: .public) titles, \(last.newChapters, privacy: .public) new chapters, \(last.skipped, privacy: .public) skipped, \(last.failures.count, privacy: .public) failed")
            for failure in last.failures {
                updatesLog.error("\(failure.title, privacy: .public): \(failure.message, privacy: .public)")
            }
        }
    }

    func stopLibraryUpdate() {
        libraryUpdateTask?.cancel()
    }

    /// The launch check: runs Update Library when it is on in Settings, the last run is older
    /// than the interval, and (if asked) the network is not metered.
    func updateLibraryIfDue() async {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: YomiSettings.autoUpdateKey), libraryCount > 0,
              LibraryUpdateSchedule.isDue(
                lastRun: YomiSettings.lastLibraryUpdate, everyHours: defaults.integer(forKey: YomiSettings.autoUpdateHoursKey))
        else { return }
        if defaults.bool(forKey: YomiSettings.skipMeteredKey), await NetworkCheck.isMetered() {
            updatesLog.info("Automatic update skipped: metered network")
            return
        }
        updateLibrary()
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

    // MARK: Back Up Now

    /// Writes a plain Android-format backup to Application Support/Yomi/Backups, keeping the
    /// newest 3. Connected to Google Drive: uploads it to "Yomi Backups", where the Android app
    /// restores from, and says how that went. Not connected: reveals the file in Finder.
    func backUpNow() {
        guard let database, !isBackingUp else { return }
        isBackingUp = true
        Task {
            defer {
                isBackingUp = false
                isUploadingBackup = false
            }
            let url: URL
            switch await Self.writeBackup(database) {
            case .success(let saved): url = saved
            case .failure(let error):
                backupError = error.localizedDescription
                return
            }
            guard let client = drive.client else {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                return
            }
            isUploadingBackup = true
            switch await Self.upload(url, to: client) {
            case .success:
                backupNotice = BackupNotice(
                    title: "Uploaded to Google Drive",
                    message: "\(url.lastPathComponent) is in “\(DriveClient.folderName)” in your Google Drive and on this Mac.",
                    file: url)
            case .failure(let error):
                backupNotice = BackupNotice(
                    title: "Couldn’t upload to Google Drive",
                    message: "\(error.localizedDescription) The backup is saved on this Mac.",
                    file: url)
            }
        }
    }

    @concurrent
    nonisolated private static func upload(_ url: URL, to client: DriveClient) async -> Result<Void, any Error> {
        do {
            try await client.upload(Data(contentsOf: url), name: url.lastPathComponent)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    /// Restore from Google Drive (step 5 adds the list to pick from): downloads the file and
    /// hands it to the import sheet, which asks for a passphrase when it needs one.
    func restoreFromDrive(fileID: String) {
        guard let client = drive.client, canImport else { return }
        Task {
            do {
                let file = try await client.download(fileID)
                if let job = importFlow.fileLoaded(file) { run(job) }
            } catch {
                importFlow.fileFailed(error)
            }
        }
    }

    @concurrent
    nonisolated private static func writeBackup(_ database: AppDatabase) async -> Result<URL, any Error> {
        Result { try LocalBackups.standard().save(try database.exportBackup(passphrase: nil)) }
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

/// The result of a Back Up Now that went to Google Drive.
struct BackupNotice {
    let title: String
    let message: String
    /// The local copy, for Show in Finder.
    let file: URL
}
