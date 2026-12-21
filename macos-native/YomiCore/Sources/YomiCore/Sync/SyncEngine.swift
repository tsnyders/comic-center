import Foundation

/// What a device remembers between syncs: its id, its own file in Drive, the other devices'
/// files already merged (by modified time) and the newest change its file already holds.
public struct SyncState: Codable, Sendable, Equatable {
    public var deviceId: String
    public var fileId: String?
    public var seen: [String: Date]
    public var writtenThrough: Int64

    public init(deviceId: String, fileId: String? = nil, seen: [String: Date] = [:], writtenThrough: Int64 = 0) {
        self.deviceId = deviceId
        self.fileId = fileId
        self.seen = seen
        self.writtenThrough = writtenThrough
    }

    /// A new device: a random lowercase UUID.
    public static func newDevice() -> SyncState { SyncState(deviceId: UUID().uuidString.lowercased()) }

    public var fileName: String { SyncEngine.fileName(deviceId: deviceId) }
}

/// What one cycle did. `skipped` names files that were not merged (another format version, or
/// unreadable), for the log.
public struct SyncResult: Sendable, Equatable {
    public var state: SyncState
    public var merged: Bool
    public var skipped: [String]
}

/// One reading-sync cycle against the "Yomi Sync" folder in Google Drive (docs/sync-format.md):
/// read the other devices' changed files, merge them into the database in one transaction, and
/// write this device's file when it has something newer.
public struct SyncEngine: Sendable {
    public static let folderName = "Yomi Sync"
    static let prefix = "yomi-sync-"

    public static func fileName(deviceId: String) -> String { "\(prefix)\(deviceId).json" }

    let drive: DriveClient
    let database: AppDatabase
    let platform: String

    public init(drive: DriveClient, database: AppDatabase, platform: String = "mac") {
        self.drive = drive
        self.database = database
        self.platform = platform
    }

    /// Runs one cycle; its `state` is kept for the next.
    public func sync(_ state: SyncState, now: Date = Date()) async throws -> SyncResult {
        var state = state
        let folder = try await drive.findOrCreateFolder(named: Self.folderName)
        let listed = try await drive.files(in: folder)
        let own = state.fileName
        if state.fileId == nil { state.fileId = listed.first { (file: DriveFile) in file.name == own }?.id }

        var incoming: [SyncFile] = []
        var seen: [String: Date] = [:]
        var skipped: [String] = []
        for file in listed where file.name != own && file.name.hasPrefix(Self.prefix) && file.name.hasSuffix(".json") {
            let modified = file.modifiedTime ?? .distantPast
            seen[file.id] = modified
            guard state.seen[file.id] != modified || file.modifiedTime == nil else { continue }
            let data = try await drive.download(file.id)
            // An unreadable file or another version is skipped, and not read again until it changes.
            guard let decoded = try? JSONDecoder().decode(SyncFile.self, from: data), decoded.v == SyncFile.version
            else {
                skipped.append(file.name)
                continue
            }
            if decoded.deviceId != state.deviceId { incoming.append(decoded) }
        }

        let changed = try database.mergeSync(incoming, now: now)
        let newest = try database.newestSyncChange()
        if state.fileId == nil || changed || newest > state.writtenThrough {
            let data = try database.syncFileData(deviceId: state.deviceId, platform: platform, now: now)
            if let id = state.fileId {
                do {
                    try await drive.update(id, data: data)
                } catch DriveError.notFound {
                    state.fileId = try await drive.create(data, name: own, folder: folder)
                }
            } else {
                state.fileId = try await drive.create(data, name: own, folder: folder)
            }
            state.writtenThrough = newest
        }
        state.seen = seen
        return SyncResult(state: state, merged: changed, skipped: skipped)
    }
}

extension AppDatabase {
    /// This device's sync file as JSON.
    public func syncFileData(deviceId: String, platform: String = "mac", now: Date = Date()) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        return try encoder.encode(syncFile(deviceId: deviceId, platform: platform, now: now))
    }
}
