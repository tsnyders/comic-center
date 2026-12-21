import Foundation
import GRDB

/// Titles in Android backups that were added through Tachiyomi extensions still carry
/// `tachiyomi:<number>` source ids and Tachiyomi's site paths as ids. The Android app has no
/// mapping for them, so they cannot refresh. These sites have Mac sources; this maps
/// their ids to those sources' own formats. Everything else is left alone.
enum LegacySource {
    static let allManga = "tachiyomi:4709139914729853090"
    static let asuraScans = "tachiyomi:6247824327199706550"
    static let mangaTaro = "tachiyomi:8358097306709528603"
    /// MD5("mangatown/en/1"); Tachiyomi's MangaHere is 2488379533137806105.
    static let mangaTown = "tachiyomi:2703831045012166262"
    static let ids = [allManga, asuraScans, mangaTaro, mangaTown]

    struct Manga: Equatable {
        let sourceID: String
        let mangaID: String
        let url: URL?
        var sourceKey: String { MangaRecord.sourceKey(sourceID: sourceID, mangaID: mangaID) }
    }

    /// The Mac source and manga id for a legacy title, or nil when the source or id is not one we map.
    static func manga(sourceID: String, mangaID: String) -> Manga? {
        switch sourceID {
        case allManga:
            // "/manga/boMxbrZ8AB8H7qMvv/chainsaw-man"
            guard let id = mangaID.firstMatch(of: #/^/manga/([A-Za-z0-9]+)(?:/|$)/#)?.1 else { return nil }
            return Manga(sourceID: "all_manga_en", mangaID: String(id), url: URL(string: "https://allmanga.to/manga/\(id)"))
        case asuraScans:
            // "/series/dungeon-odyssey"
            guard let slug = mangaID.wholeMatch(of: #/^/series/([A-Za-z0-9_-]+)/?/#)?.1 else { return nil }
            return Manga(sourceID: "asurascans_en", mangaID: String(slug), url: URL(string: "https://asurascans.com/comics/\(slug)"))
        case mangaTaro:
            // {"id":"156247","slug":"blame"}; slugs may be percent-encoded, the source uses them decoded.
            guard let object = try? JSONSerialization.jsonObject(with: Data(mangaID.utf8)) as? [String: Any],
                  let raw = object["slug"] as? String, !raw.isEmpty
            else { return nil }
            let slug = raw.removingPercentEncoding ?? raw
            guard !slug.contains("/") else { return nil }
            let path = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
            return Manga(sourceID: "mangataro_en", mangaID: slug, url: URL(string: "https://mangataro.org/manga/\(path)"))
        case mangaTown:
            // "/manga/tsuki_ga_michibiku_isekai_douchuu/"
            guard let slug = mangaID.wholeMatch(of: #/^/manga/([A-Za-z0-9_-]+)/?/#)?.1 else { return nil }
            return Manga(sourceID: "mangatown_en", mangaID: String(slug), url: URL(string: "https://www.mangatown.com/manga/\(slug)/"))
        default:
            return nil
        }
    }

    /// The Mac source's id for a legacy chapter id, or nil when it has no known shape.
    static func chapterID(sourceID: String, chapterID: String) -> String? {
        switch sourceID {
        case allManga:
            // "/read/{id}/{slug}/chapter-76.1-sub", "/manga/{id}/{slug}/chapter-1-sub" → "{id}|76.1"
            guard let match = chapterID.wholeMatch(
                of: #/^/(?:read|manga)/([A-Za-z0-9]+)/(?:[^/]+/)?chapter-([0-9]+(?:\.[0-9]+)?)-sub/#)
            else { return nil }
            return "\(match.1)|\(match.2)"
        case asuraScans:
            // "/series/{slug}/chapter/148" → "{slug}::148::148", the shape Android gives chapters
            // without a uuid; AsuraScansSource loads it from series/{slug}/chapters/148.
            guard let match = chapterID.wholeMatch(of: #/^/series/([A-Za-z0-9_-]+)/chapter/([0-9]+(?:\.[0-9]+)?)/?/#)
            else { return nil }
            let number = match.2
            return number.contains(".") ? "\(match.1)::::\(number)" : "\(match.1)::\(number)::\(number)"
        case mangaTaro:
            // "/read/blame/ch3-156265", "/read/{slug}/ch10-5-50291" → "156265"
            guard let id = chapterID.wholeMatch(of: #/^/read/[^/]+/ch[^/]*-([0-9]+)/?/#)?.1 else { return nil }
            return String(id)
        case mangaTown:
            // "/manga/{slug}/c107.2/", "/manga/{slug}/v01/c001/" → "{slug}/c107.2", MangaTownSource's ids
            guard let match = chapterID.wholeMatch(of: #/^/manga/([A-Za-z0-9_-]+/(?:v[0-9A-Za-z.]+/)?c[0-9.]+)/?/#)
            else { return nil }
            return String(match.1)
        default:
            return nil
        }
    }
}

// MARK: - Migration v4

extension LegacySource {
    /// Moves legacy titles already in the database to their Mac source. A title that already
    /// exists under the new id absorbs the legacy one: chapters merge by id, else by a number
    /// only one chapter has, read state only goes forward, and nothing is duplicated.
    static func migrate(_ db: Database) throws {
        let placeholders = ids.map { _ in "?" }.joined(separator: ",")
        let rows = try Row.fetchAll(
            db, sql: "SELECT * FROM manga WHERE sourceID IN (\(placeholders)) ORDER BY id",
            arguments: StatementArguments(ids))
        for old in rows {
            let oldID: Int64 = old["id"]
            let legacySource: String = old["sourceID"]
            guard let mapped = manga(sourceID: legacySource, mangaID: old["sourceMangaID"]) else { continue }
            let rename = { (id: String) in chapterID(sourceID: legacySource, chapterID: id) ?? id }
            let oldResume: String? = old["lastChapterID"]

            if let target = try Row.fetchOne(db, sql: "SELECT * FROM manga WHERE sourceKey = ?", arguments: [mapped.sourceKey]) {
                let targetID: Int64 = target["id"]
                let renamed = try moveChapters(db, from: oldID, to: targetID, rename: rename, matchNumbers: true)
                try absorb(db, old: old, into: target, url: mapped.url, resume: oldResume.map { renamed[$0] ?? rename($0) })
                try db.execute(
                    sql: "INSERT OR IGNORE INTO manga_category (mangaID, categoryID) SELECT ?, categoryID FROM manga_category WHERE mangaID = ?",
                    arguments: [targetID, oldID])
                // Migrations run with foreign keys off, so nothing cascades.
                try db.execute(sql: "DELETE FROM manga_category WHERE mangaID = ?", arguments: [oldID])
                try db.execute(sql: "DELETE FROM chapter WHERE mangaID = ?", arguments: [oldID])
                try db.execute(sql: "DELETE FROM manga WHERE id = ?", arguments: [oldID])
            } else {
                let renamed = try moveChapters(db, from: oldID, to: oldID, rename: rename, matchNumbers: false)
                try db.execute(
                    sql: """
                        UPDATE manga SET sourceID = ?, sourceMangaID = ?, sourceKey = ?, url = ?, lastChapterID = ?
                        WHERE id = ?
                        """,
                    arguments: [mapped.sourceID, mapped.mangaID, mapped.sourceKey, mapped.url?.absoluteString,
                                oldResume.map { renamed[$0] ?? rename($0) }, oldID])
            }
        }
    }

    /// Gives every chapter of `from` its new id under `to`, merging into a chapter `to` already has.
    /// Returns old id → the id the chapter ended up with.
    private static func moveChapters(
        _ db: Database, from: Int64, to: Int64, rename: (String) -> String, matchNumbers: Bool
    ) throws -> [String: String] {
        var renamed: [String: String] = [:]
        for chapter in try Row.fetchAll(db, sql: "SELECT * FROM chapter WHERE mangaID = ? ORDER BY id", arguments: [from]) {
            let rowID: Int64 = chapter["id"]
            let oldID: String = chapter["sourceChapterID"]
            let newID = rename(oldID)
            if from == to && newID == oldID { continue }
            var existing = try Row.fetchOne(
                db, sql: "SELECT * FROM chapter WHERE mangaID = ? AND sourceChapterID = ? AND id != ?",
                arguments: [to, newID, rowID])
            if existing == nil, matchNumbers, let number: Double = chapter["number"] {
                let same = try Row.fetchAll(
                    db, sql: "SELECT * FROM chapter WHERE mangaID = ? AND number = ? LIMIT 2", arguments: [to, number])
                if same.count == 1 { existing = same[0] }
            }
            if let existing {
                try mergeProgress(db, of: chapter, into: existing["id"])
                try db.execute(sql: "DELETE FROM chapter WHERE id = ?", arguments: [rowID])
                renamed[oldID] = existing["sourceChapterID"]
            } else {
                try db.execute(
                    sql: "UPDATE chapter SET mangaID = ?, sourceChapterID = ? WHERE id = ?",
                    arguments: [to, newID, rowID])
                renamed[oldID] = newID
            }
        }
        return renamed
    }

    /// Read state only goes forward: read stays read, the furthest page and latest read time win.
    private static func mergeProgress(_ db: Database, of chapter: Row, into id: Int64) throws {
        let readAt: Date? = chapter["readAt"]
        let current: Date? = try Date.fetchOne(db, sql: "SELECT readAt FROM chapter WHERE id = ?", arguments: [id])
        try db.execute(
            sql: """
                UPDATE chapter SET isRead = isRead OR ?, lastPageRead = MAX(lastPageRead, ?),
                pageCount = MAX(pageCount, ?), readAt = ? WHERE id = ?
                """,
            arguments: [chapter["isRead"] as Bool, chapter["lastPageRead"] as Int, chapter["pageCount"] as Int,
                        later(current, readAt), id])
    }

    /// Folds the legacy title's library state into the title already under the new id.
    private static func absorb(_ db: Database, old: Row, into target: Row, url: URL?, resume: String?) throws {
        let oldReadAt: Date? = old["lastReadAt"]
        let targetReadAt: Date? = target["lastReadAt"]
        let targetResume: String? = target["lastChapterID"]
        let useOld = resume != nil && (targetResume == nil || oldReadAt.map { at in targetReadAt.map { at > $0 } ?? true } ?? false)
        let oldAdded: Date? = old["dateAdded"]
        let targetAdded: Date? = target["dateAdded"]
        let added = [oldAdded, targetAdded].compactMap { $0 }.min()
        var arguments: StatementArguments = [old["inLibrary"] as Bool, added, old["genres"] as String, url?.absoluteString]
        for column in ["coverURL", "author", "artist", "description", "readingMode"] {
            arguments += [old[column] as String?]
        }
        var resumeSQL = ""
        if useOld {
            resumeSQL = ", lastChapterID = ?, lastChapterNumber = ?, lastPage = ?, lastReadAt = ?"
            arguments += [resume, old["lastChapterNumber"] as Double?, old["lastPage"] as Int, oldReadAt]
        }
        arguments += [target["id"] as Int64]
        try db.execute(
            sql: """
                UPDATE manga SET inLibrary = inLibrary OR ?, dateAdded = ?,
                genres = CASE genres WHEN '[]' THEN ? ELSE genres END, url = COALESCE(url, ?),
                coverURL = COALESCE(coverURL, ?), author = COALESCE(author, ?),
                artist = COALESCE(artist, ?), description = COALESCE(description, ?),
                readingMode = COALESCE(readingMode, ?)\(resumeSQL)
                WHERE id = ?
                """,
            arguments: arguments)
    }

    private static func later(_ a: Date?, _ b: Date?) -> Date? {
        guard let a else { return b }
        guard let b else { return a }
        return max(a, b)
    }
}
