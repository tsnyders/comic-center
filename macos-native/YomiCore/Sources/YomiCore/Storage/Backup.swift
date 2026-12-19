import Foundation
import GRDB
import _CryptoExtras

/// Imports backups made by the Android app (`lib/core/services/backup_service.dart`).
///
/// File format v2: one JSON header line, a newline, then the body:
///   `{"v":2,"enc":"none"}` + the payload JSON, or
///   `{"v":2,"enc":"pbkdf2-aes256-cbc","salt":…,"iter":N,"iv":…}` + base64
///   AES-256-CBC (PKCS#7) of the payload, keyed by PBKDF2-HMAC-SHA256(passphrase).
/// Legacy files are a bare payload, or `{"enc":true,…}` encrypted with a key that
/// never left the old device; those cannot be read here.
///
/// The library merges the way the Android restore does: read state only ever
/// goes forward and nothing local is deleted. Of the app settings, only per-title
/// reading directions are imported.
public enum Backup {
    /// True when the file is a v2 backup locked with a passphrase.
    public static func needsPassphrase(_ file: Data) -> Bool {
        header(file)?["enc"] as? String == passphraseScheme
    }

    static let passphraseScheme = "pbkdf2-aes256-cbc"
    static let maxIterations = 1_000_000

    /// The decrypted payload JSON of a backup file.
    static func payload(_ file: Data, passphrase: String?) throws -> Data {
        guard let header = header(file) else {
            let legacy = try? JSONSerialization.jsonObject(with: file) as? [String: Any]
            guard let legacy else { throw BackupError.invalid("Backup file is not valid JSON.") }
            if legacy["enc"] as? Bool == true { throw BackupError.legacyEncrypted }
            return file
        }
        let body = file.firstIndex(of: UInt8(ascii: "\n")).map { file[file.index(after: $0)...] } ?? Data()
        switch header["enc"] as? String {
        case "none":
            return Data(body)
        case passphraseScheme:
            guard let passphrase else { throw BackupError.passphraseRequired }
            guard let salt = (header["salt"] as? String).flatMap({ Data(base64Encoded: $0) }),
                  let ivData = (header["iv"] as? String).flatMap({ Data(base64Encoded: $0) }),
                  let iv = try? AES._CBC.IV(ivBytes: ivData),
                  let iterations = header["iter"] as? Int, (1...maxIterations).contains(iterations)
            else { throw BackupError.invalid("Encrypted backup header is incomplete.") }
            let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let ciphertext = Data(base64Encoded: text) else { throw BackupError.wrongPassphrase }
            let key = try KDF.Insecure.PBKDF2.deriveKey(
                from: Data(passphrase.utf8), salt: salt, using: .sha256, outputByteCount: 32,
                unsafeUncheckedRounds: iterations)
            // CBC padding accepts about 1 in 256 wrong keys; garbage JSON means the same.
            guard let plain = try? AES._CBC.decrypt(ciphertext, using: key, iv: iv),
                  (try? JSONSerialization.jsonObject(with: plain)) is [String: Any]
            else { throw BackupError.wrongPassphrase }
            return plain
        case let other:
            throw BackupError.invalid("Unsupported backup encryption \"\(other ?? "")\".")
        }
    }

    /// The v2 header line, or nil for legacy files.
    private static func header(_ file: Data) -> [String: Any]? {
        let line = file.firstIndex(of: UInt8(ascii: "\n")).map { file[..<$0] } ?? file[...]
        let header = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
        return header?["v"] as? Int == 2 ? header : nil
    }
}

public enum BackupError: Error, Equatable, LocalizedError {
    case passphraseRequired
    case wrongPassphrase
    /// A v1 backup encrypted with the old device's own key.
    case legacyEncrypted
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .passphraseRequired: "This backup is protected with a passphrase."
        case .wrongPassphrase: "Wrong backup passphrase."
        case .legacyEncrypted:
            "This backup uses the old device-only encryption, which only that device can open. "
            + "On the Android app, set a backup passphrase, make a fresh backup and import that."
        case .invalid(let message): message
        }
    }
}

public struct BackupImportResult: Sendable, Equatable {
    public let mangaCount: Int
    public let chapterCount: Int
    /// Chapters from the backup that are read after the merge.
    public let readChapterCount: Int
    /// The backup's category list, in its order.
    public let categories: [String]
}

extension AppDatabase {
    /// Merges an Android backup into the library: titles, chapters with read state
    /// and progress (History comes from chapter `readAt`), categories and resume
    /// points. Everything is validated before anything is written.
    @discardableResult
    public func importBackup(_ file: Data, passphrase: String? = nil, now: Date = Date()) throws -> BackupImportResult {
        let payload: BackupPayload
        do {
            payload = try JSONDecoder().decode(BackupPayload.self, from: try Backup.payload(file, passphrase: passphrase))
        } catch let error as BackupError {
            throw error
        } catch {
            throw BackupError.invalid("Backup has an unexpected structure.")
        }
        try payload.validate()
        let manga = payload.manga ?? []
        var chapterCount = 0
        var readChapterCount = 0
        try writer.write { db in
            for name in payload.categories ?? [] where !name.isEmpty {
                _ = try CategoryRecord.findOrCreate(db, name: name)
            }
            let directions = payload.readingModes
            for item in manga {
                let (entry, mapped) = item.mappingLegacySource()
                // A mapped entry's chapter ids differ from the ones a refresh stores, so its
                // chapters also match by number.
                let merged = try entry.merge(
                    into: db, now: now, matchingNumbers: mapped, readingMode: directions[item.sourceKey])
                chapterCount += merged.chapters
                readChapterCount += merged.read
            }
        }
        return BackupImportResult(
            mangaCount: manga.count, chapterCount: chapterCount, readChapterCount: readChapterCount,
            categories: payload.categories ?? [])
    }
}

// MARK: - Payload

private struct BackupPayload: Decodable {
    let version: Int?
    let categories: [String]?
    let manga: [BackupManga]?
    let settings: [String: BackupSetting]?

    /// Per-title directions from `reader.direction.manga.<sourceKey>`, Android's `ReadingDirection` index.
    var readingModes: [String: MangaRecord.ReadingMode] {
        var modes: [String: MangaRecord.ReadingMode] = [:]
        for (key, value) in settings ?? [:] where key.hasPrefix(Backup.directionKeyPrefix) {
            guard let index = value.int, Backup.directionOrder.indices.contains(index) else { continue }
            modes[String(key.dropFirst(Backup.directionKeyPrefix.count))] = Backup.directionOrder[index]
        }
        return modes
    }

    func validate() throws {
        guard let version else { throw BackupError.invalid("Backup file is missing the version field.") }
        guard version == 1 else {
            throw BackupError.invalid("Unsupported backup version \(version) (expected 1).")
        }
        guard let manga else { throw BackupError.invalid("Backup is missing its library entries.") }
        for item in manga { try item.validate() }
    }
}

private struct BackupManga: Decodable {
    var sourceKey: String
    var sourceId, sourceMangaId, sourceUrl: String?
    let title, coverUrl, author, artist, description: String?
    var lastReadChapterId: String?
    let status, lastReadAt, addedToLibrary: String?
    let genres, categories: [String]?
    let lastReadChapterNumber: Double?
    let lastReadPage: Int?
    var chapters, readChapters: [BackupChapter]?

    /// Old backups list only `readChapters`, whose entries count as read.
    var allChapters: [BackupChapter] { chapters ?? readChapters ?? [] }

    func validate() throws {
        guard !sourceKey.isEmpty else {
            throw BackupError.invalid("Backup contains a manga entry with a missing or empty sourceKey.")
        }
        guard (lastReadPage ?? 0) >= 0 else { throw BackupError.invalid("Invalid reading position in backup.") }
        for chapter in allChapters { try chapter.validate() }
    }

    /// The entry moved to its Mac source when it carries a legacy Tachiyomi id (`LegacySource`).
    func mappingLegacySource() -> (entry: BackupManga, mapped: Bool) {
        guard let legacy = sourceId,
              let mapped = LegacySource.manga(sourceID: legacy, mangaID: sourceMangaId ?? "")
        else { return (self, false) }
        let rename = { (id: String) in LegacySource.chapterID(sourceID: legacy, chapterID: id) ?? id }
        let renameAll = { (list: [BackupChapter]?) in
            list?.map { chapter in
                var chapter = chapter
                chapter.sourceChapterId = rename(chapter.sourceChapterId)
                return chapter
            }
        }
        var entry = self
        entry.sourceKey = mapped.sourceKey
        entry.sourceId = mapped.sourceID
        entry.sourceMangaId = mapped.mangaID
        entry.sourceUrl = mapped.url?.absoluteString
        entry.lastReadChapterId = lastReadChapterId.map(rename)
        entry.chapters = renameAll(chapters)
        entry.readChapters = renameAll(readChapters)
        return (entry, true)
    }

    /// Upserts the title and its chapters; returns the chapters merged and how many of them are read.
    func merge(
        into db: Database, now: Date, matchingNumbers: Bool, readingMode: MangaRecord.ReadingMode? = nil
    ) throws -> (chapters: Int, read: Int) {
        var manga = try MangaRecord.filter(Column("sourceKey") == sourceKey).fetchOne(db)
            ?? {
                var new = MangaRecord(sourceID: sourceId ?? "", sourceMangaID: sourceMangaId ?? "", title: "")
                new.sourceKey = sourceKey
                return new
            }()
        let importedReadAt = backupDate(lastReadAt)
        // The backup's resume point wins when there is none here or it is newer.
        let useImportedResume: Bool
        if manga.lastChapterID == nil {
            useImportedResume = true
        } else if let importedReadAt {
            useImportedResume = manga.lastReadAt.map { importedReadAt > $0 } ?? true
        } else {
            useImportedResume = false
        }

        manga.title = title ?? "Unknown"
        manga.url = sourceUrl.flatMap(URL.init(string:)) ?? manga.url
        manga.coverURL = coverUrl.flatMap(URL.init(string:)) ?? manga.coverURL
        manga.author = author ?? manga.author
        manga.artist = artist ?? manga.artist
        manga.description = description ?? manga.description
        manga.genres = union(manga.genres, genres ?? [])
        manga.status = MangaStatus(loose: status)
        manga.inLibrary = true
        manga.dateAdded = manga.dateAdded ?? backupDate(addedToLibrary) ?? now
        manga.updatedAt = now
        manga.readingMode = readingMode ?? manga.readingMode
        if useImportedResume, let lastReadChapterId {
            manga.lastChapterID = lastReadChapterId
            manga.lastChapterNumber = lastReadChapterNumber
            manga.lastPage = lastReadPage ?? 0
            manga.lastReadAt = importedReadAt
        }
        try manga.save(db)
        guard let mangaID = manga.id else { return (0, 0) }

        var read = 0
        let incomingIDs = Set(allChapters.map(\.sourceChapterId))
        for item in allChapters {
            var chapter = try ChapterRecord
                .filter(Column("mangaID") == mangaID && Column("sourceChapterID") == item.sourceChapterId)
                .fetchOne(db)
                ?? (matchingNumbers ? sameNumber(db, mangaID: mangaID, item: item, excluding: incomingIDs) : nil)
                ?? ChapterRecord(
                    mangaID: mangaID, sourceChapterID: item.sourceChapterId, title: item.title ?? "",
                    number: item.number)
            chapter.volume = item.volume ?? chapter.volume
            chapter.scanlator = item.scanlator ?? chapter.scanlator
            chapter.language = item.language ?? chapter.language
            chapter.uploadDate = backupDate(item.uploadDate) ?? chapter.uploadDate
            chapter.isRead = chapter.isRead || (item.isRead ?? (chapters == nil))
            chapter.lastPageRead = max(chapter.lastPageRead, item.lastPageRead ?? 0)
            chapter.pageCount = max(chapter.pageCount, item.pageCount ?? 0)
            if let readAt = backupDate(item.readAt), chapter.readAt.map({ readAt > $0 }) ?? true {
                chapter.readAt = readAt
            }
            try chapter.save(db)
            if chapter.isRead { read += 1 }
            if manga.lastChapterID == item.sourceChapterId {
                manga.lastChapterID = chapter.sourceChapterID
            }
            if manga.lastChapterID == chapter.sourceChapterID {
                manga.lastPage = max(manga.lastPage, chapter.lastPageRead)
            }
        }
        try manga.save(db)
        try manga.addToCategories(db, names: categories ?? [])
        return (allChapters.count, read)
    }

    /// The one stored chapter with this number, unless the backup
    /// lists that chapter under its own id.
    private func sameNumber(
        _ db: Database, mangaID: Int64, item: BackupChapter, excluding incoming: Set<String>
    ) throws -> ChapterRecord? {
        guard let number = item.number else { return nil }
        let matches = try ChapterRecord
            .filter(Column("mangaID") == mangaID && Column("number") == number).limit(2).fetchAll(db)
        guard matches.count == 1, !incoming.contains(matches[0].sourceChapterID) else { return nil }
        return matches[0]
    }
}

/// A settings value. Only whole numbers are read; bools, text and lists decode as nil.
private struct BackupSetting: Decodable {
    let int: Int?

    init(from decoder: any Decoder) throws {
        int = try? decoder.singleValueContainer().decode(Int.self)
    }
}

private struct BackupChapter: Decodable {
    var sourceChapterId: String
    let title, scanlator, language, uploadDate, readAt: String?
    let number, volume: Double?
    let isRead: Bool?
    let lastPageRead, pageCount: Int?

    func validate() throws {
        guard !sourceChapterId.isEmpty else { throw BackupError.invalid("Invalid chapter record in backup.") }
        guard (lastPageRead ?? 0) >= 0, (pageCount ?? 0) >= 0 else {
            throw BackupError.invalid("Invalid reading position in backup.")
        }
    }
}

/// The Android app writes local time without a zone; read it as this Mac's.
private func backupDate(_ text: String?) -> Date? {
    text.flatMap { Date.iso8601($0, defaultZone: .current) }
}

private func union(_ existing: [String], _ added: [String]) -> [String] {
    var result = existing
    for item in added where !result.contains(item) { result.append(item) }
    return result
}
