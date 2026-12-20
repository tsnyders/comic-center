import AppKit
import Foundation
import Observation
import os
import YomiCore

private let syncLog = Logger(subsystem: "com.comiccenter.yomi.mac", category: "sync")

/// Automatic reading sync with the Android app through Google Drive's "Yomi Sync" folder
/// (docs/sync-format.md). Runs at launch, when the app becomes active, every 60 s while it is
/// active and 5 s after a local change; page turns wait for the 60 s cycle. Only while signed
/// in to Google, and never with a pop-up: Settings › Backups shows the last sync or the error.
@MainActor @Observable
final class ReadingSync {
    private(set) var lastSynced: Date?
    private(set) var error: String?
    private(set) var isSyncing = false
    /// Called after a sync changed the library, for counts the views do not observe.
    @ObservationIgnored var onMerged: (() -> Void)?

    @ObservationIgnored private let drive: DriveConnection
    @ObservationIgnored private var database: AppDatabase?
    @ObservationIgnored private var state: SyncState
    @ObservationIgnored private var runAgain = false
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var changes: Task<Void, Never>?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    private static let stateKey = "readingSync.state"
    private static let lastSyncedKey = "readingSync.lastSynced"
    private static let interval: Duration = .seconds(60)
    private static let afterChange: Duration = .seconds(5)

    init(drive: DriveConnection) {
        self.drive = drive
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.stateKey),
           let saved = try? JSONDecoder().decode(SyncState.self, from: data) {
            state = saved
        } else {
            state = SyncState.newDevice()
        }
        lastSynced = defaults.object(forKey: Self.lastSyncedKey) as? Date
        saveState()

        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { @Sendable [weak self] (_: Notification) in
            Task { @MainActor in self?.becameActive() }
        })
        observers.append(center.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { @Sendable [weak self] (_: Notification) in
            Task { @MainActor in self?.stopTimer() }
        })
        watchSignIn()
    }

    /// Starts syncing `database`: now, and after each local change.
    func start(database: AppDatabase) {
        self.database = database
        changes?.cancel()
        changes = Task { [weak self] in
            do {
                for try await newest in database.syncChanges() {
                    guard let self else { return }
                    if newest > self.state.writtenThrough { self.syncSoon() }
                }
            } catch {
                syncLog.error("Change feed stopped: \(error.localizedDescription, privacy: .public)")
            }
        }
        if NSApplication.shared.isActive { startTimer() }
        syncNow()
    }

    /// One cycle now; a cycle already running is followed by another.
    func syncNow() {
        guard let database, let client = drive.client else { return }
        debounce?.cancel()
        guard !isSyncing else {
            runAgain = true
            return
        }
        isSyncing = true
        let engine = SyncEngine(drive: client, database: database)
        Task {
            let result = await Self.run(engine, state)
            isSyncing = false
            switch result {
            case .success(let cycle):
                state = cycle.state
                saveState()
                let now = Date()
                lastSynced = now
                UserDefaults.standard.set(now, forKey: Self.lastSyncedKey)
                error = nil
                for name in cycle.skipped {
                    syncLog.notice("Skipped \(name, privacy: .public): another format version or unreadable")
                }
                if cycle.merged {
                    syncLog.info("Merged reading progress from other devices")
                    onMerged?()
                }
            case .failure(let failure):
                error = failure.localizedDescription
                syncLog.error("Sync failed: \(failure.localizedDescription, privacy: .public)")
            }
            if runAgain {
                runAgain = false
                syncNow()
            }
        }
    }

    @concurrent
    nonisolated private static func run(_ engine: SyncEngine, _ state: SyncState) async -> Result<SyncResult, any Error> {
        do {
            return .success(try await engine.sync(state))
        } catch {
            return .failure(error)
        }
    }

    /// 5 s after the last of a burst of changes.
    private func syncSoon() {
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: Self.afterChange)
            guard !Task.isCancelled else { return }
            self?.syncNow()
        }
    }

    private func becameActive() {
        startTimer()
        syncNow()
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.interval)
                guard !Task.isCancelled, let self else { return }
                self.syncNow()
            }
        }
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    /// Syncs as soon as the account is connected (also when the Keychain is read at launch).
    private func watchSignIn() {
        withObservationTracking {
            _ = drive.isSignedIn
        } onChange: { @Sendable [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.watchSignIn()
                if self.drive.isSignedIn { self.syncNow() } else { self.error = nil }
            }
        }
    }

    private func saveState() {
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: Self.stateKey)
        }
    }
}
