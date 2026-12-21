import Foundation

/// The steps of importing an Android backup, without any UI:
/// pick a file → passphrase (only for locked backups) → importing → summary or error.
/// The app keeps one in its model and shows a view for each `phase`.
public struct BackupImportFlow: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case idle
        /// Waiting for the passphrase; `retry` after a wrong one.
        case passphrase(retry: Bool)
        case importing
        case finished(BackupImportResult)
        /// The importer's error message.
        case failed(String)
    }

    /// One import to run: the file and the passphrase to open it with.
    public struct Job: Sendable, Equatable {
        public let file: Data
        public let passphrase: String?

        /// Imports into `database` off the caller's actor.
        @concurrent
        public func run(on database: AppDatabase) async -> Result<BackupImportResult, any Error> {
            Result { try database.importBackup(file, passphrase: passphrase) }
        }
    }

    public private(set) var phase: Phase = .idle
    /// The chosen file, kept while the passphrase is asked for.
    private var file: Data?

    public init() {}

    /// True while a sheet should be up (passphrase, progress or result).
    public var isPresenting: Bool { phase != .idle }

    /// The file was read. Returns the job to run, or nil when a passphrase is needed first.
    public mutating func fileLoaded(_ file: Data) -> Job? {
        guard phase == .idle else { return nil }
        if Backup.needsPassphrase(file) {
            self.file = file
            phase = .passphrase(retry: false)
            return nil
        }
        phase = .importing
        return Job(file: file, passphrase: nil)
    }

    /// The file could not be read.
    public mutating func fileFailed(_ error: any Error) {
        phase = .failed(Self.message(for: error))
    }

    /// Returns the job to run with the passphrase, or nil when it is empty or nothing waits for one.
    public mutating func passphraseEntered(_ passphrase: String) -> Job? {
        guard case .passphrase = phase, let file, !passphrase.isEmpty else { return nil }
        phase = .importing
        return Job(file: file, passphrase: passphrase)
    }

    /// The job ended. A wrong passphrase asks again; other errors end the flow.
    public mutating func finished(_ result: Result<BackupImportResult, any Error>) {
        guard phase == .importing else { return }
        switch result {
        case .success(let summary):
            file = nil
            phase = .finished(summary)
        case .failure(let error as BackupError) where error == .wrongPassphrase || error == .passphraseRequired:
            phase = .passphrase(retry: error == .wrongPassphrase)
        case .failure(let error):
            file = nil
            phase = .failed(Self.message(for: error))
        }
    }

    /// Closes the flow: cancel at the passphrase, or done after the result. Ignored while importing.
    public mutating func dismiss() {
        guard phase != .importing else { return }
        file = nil
        phase = .idle
    }

    static func message(for error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
