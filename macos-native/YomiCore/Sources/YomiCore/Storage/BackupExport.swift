import Foundation
import GRDB
import _CryptoExtras

/// Writes backups the Android app restores (`BackupService.export` in
/// `lib/core/services/backup_service.dart`): the same v2 envelope, payload keys,
/// PBKDF2/AES parameters and file names, so a Mac backup restores there with nothing lost.
extension Backup {
    /// Android's `pbkdf2Iterations`; salt and IV are 16 random bytes each.
    static let pbkdf2Iterations = 100_000
    /// Per-title reading direction, keyed by sourceKey, valued by Android's `ReadingDirection` index.
    static let directionKeyPrefix = "reader.direction.manga."
    static let directionOrder: [MangaRecord.ReadingMode] = [.leftToRight, .rightToLeft, .vertical]

    /// Wraps the payload JSON in the v2 envelope; a nil or empty passphrase leaves it plain.
    static func encode(_ payload: Data, passphrase: String?) throws -> Data {
        guard let passphrase, !passphrase.isEmpty else {
            return Data(#"{"v":2,"enc":"none"}"#.utf8) + Data("\n".utf8) + payload
        }
        return try encode(payload, passphrase: passphrase, salt: randomBytes(16), iv: randomBytes(16))
    }

    static func encode(_ payload: Data, passphrase: String, salt: Data, iv: Data) throws -> Data {
        let key = try KDF.Insecure.PBKDF2.deriveKey(
            from: Data(passphrase.utf8), salt: salt, using: .sha256, outputByteCount: 32,
            unsafeUncheckedRounds: pbkdf2Iterations)
        let body = try AES._CBC.encrypt(payload, using: key, iv: AES._CBC.IV(ivBytes: iv))
        // Key order as Dart's jsonEncode writes it.
        let header = #"{"v":2,"enc":"\#(passphraseScheme)","salt":"\#(salt.base64EncodedString())","#
            + #""iter":\#(pbkdf2Iterations),"iv":"\#(iv.base64EncodedString())"}"#
        return Data((header + "\n" + body.base64EncodedString()).utf8)
    }

    private static func randomBytes(_ count: Int) -> Data {
        Data((0..<count).map { _ in UInt8.random(in: .min ... .max) })
    }

    /// Dart's `toIso8601String()` of a local time: no zone, milliseconds.
    static func dateFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = format
        return formatter
    }
}

extension AppDatabase {
    /// The library as an Android-format backup file: library titles with their chapters,
    /// read state, progress and history (`readAt`), the category list, and per-title reading
    /// directions. Titles keep their stored source ids, so sources the Mac doesn't know pass through.
    public func exportBackup(passphrase: String? = nil, now: Date = Date()) throws -> Data {
        let dates = Backup.dateFormatter("yyyy-MM-dd'T'HH:mm:ss.SSS")
        let date = { (value: Date?) -> Any in value.map(dates.string(from:)) ?? NSNull() }
        let payload: [String: Any] = try writer.read { db in
            var settings: [String: Any] = [:]
            var manga: [Any] = []
            for title in try MangaRecord.filter(Column("inLibrary") == true).order(Column("id")).fetchAll(db) {
                guard let id = title.id else { continue }
                let chapters = try ChapterRecord.filter(Column("mangaID") == id).order(Column("id")).fetchAll(db)
                let categories = try CategoryRecord
                    .joining(required: CategoryRecord.hasMany(MangaCategoryRecord.self).filter(Column("mangaID") == id))
                    .order(Column("sortOrder"), Column("id"))
                    .fetchAll(db)
                if let mode = title.readingMode, let index = Backup.directionOrder.firstIndex(of: mode) {
                    settings[Backup.directionKeyPrefix + title.sourceKey] = index
                }
                manga.append([
                    "sourceKey": title.sourceKey,
                    "sourceId": title.sourceID,
                    "sourceMangaId": title.sourceMangaID,
                    "sourceUrl": title.url?.absoluteString ?? NSNull(),
                    "title": title.title,
                    "coverUrl": title.coverURL?.absoluteString ?? NSNull(),
                    "author": title.author ?? NSNull(),
                    "artist": title.artist ?? NSNull(),
                    "description": title.description ?? NSNull(),
                    "genres": title.genres,
                    "status": title.status.rawValue,
                    "categories": categories.map(\.name),
                    "lastReadChapterId": title.lastChapterID ?? NSNull(),
                    "lastReadChapterNumber": title.lastChapterNumber ?? NSNull(),
                    "lastReadPage": title.lastPage,
                    "lastReadAt": date(title.lastReadAt),
                    "addedToLibrary": date(title.dateAdded),
                    "chapters": chapters.map { (chapter: ChapterRecord) -> [String: Any] in
                        [
                            "sourceChapterId": chapter.sourceChapterID,
                            "title": chapter.title,
                            "number": chapter.number ?? NSNull(),
                            "volume": chapter.volume ?? NSNull(),
                            "scanlator": chapter.scanlator ?? NSNull(),
                            "language": chapter.language ?? NSNull(),
                            "uploadDate": date(chapter.uploadDate),
                            "pageCount": chapter.pageCount,
                            "isRead": chapter.isRead,
                            "lastPageRead": chapter.lastPageRead,
                            "readAt": date(chapter.readAt),
                        ]
                    },
                ] as [String: Any])
            }
            return [
                "version": 1,
                "app": "Yomi",
                "createdAt": dates.string(from: now),
                "categories": try CategoryRecord.order(Column("sortOrder"), Column("id")).fetchAll(db).map(\.name),
                "manga": manga,
                "settings": settings,
            ]
        }
        let json = try JSONSerialization.data(
            withJSONObject: payload, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return try Backup.encode(json, passphrase: passphrase)
    }
}

/// The local backup folder. Files are named like Android's (`yomi_backup_YYYYMMDD_HHMM.json`,
/// local time) and only the newest `keep` stay, as the Android scheduler does.
public struct LocalBackups: Sendable {
    public static let keep = 3
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    /// Application Support/Yomi/Backups, beside the library database.
    public static func standard() throws -> LocalBackups {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return LocalBackups(folder: support.appending(path: "Yomi/Backups", directoryHint: .isDirectory))
    }

    public static func fileName(for date: Date) -> String {
        "yomi_backup_\(Backup.dateFormatter("yyyyMMdd_HHmm").string(from: date)).json"
    }

    /// Writes the backup under the name for `now`, then deletes all but the newest `keep`.
    @discardableResult
    public func save(_ file: Data, now: Date = Date(), keep: Int = LocalBackups.keep) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: Self.fileName(for: now), directoryHint: .notDirectory)
        try file.write(to: url, options: .atomic)
        try prune(keep: keep)
        return url
    }

    /// The backups here, newest first. The timestamped names sort by date.
    public func list() throws -> [URL] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { (url: URL) -> Bool in
                url.lastPathComponent.hasPrefix("yomi_backup_") && url.pathExtension == "json"
            }
            .sorted { (a: URL, b: URL) -> Bool in a.lastPathComponent > b.lastPathComponent }
    }

    /// Deletes backups beyond the newest `keep`; other files in the folder are left alone.
    public func prune(keep: Int = LocalBackups.keep) throws {
        for url in try list().dropFirst(keep) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
