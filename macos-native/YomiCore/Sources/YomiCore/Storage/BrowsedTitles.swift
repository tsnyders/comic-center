import Foundation
import GRDB

extension AppDatabase {
    /// The row id for a title opened from Browse. A title already stored (in the library, or
    /// opened before) keeps its row, keyed by source and source manga id, so a library title
    /// is never duplicated; only a missing cover or link is filled in. Otherwise a new row is
    /// saved outside the library, for the title screen to refresh from the source.
    public func browsedTitleID(sourceID: String, summary: MangaSummary) async throws -> Int64 {
        try await writer.write { db in
            let key = MangaRecord.sourceKey(sourceID: sourceID, mangaID: summary.id)
            if var stored = try MangaRecord.filter(Column("sourceKey") == key).fetchOne(db), let id = stored.id {
                let before = stored
                stored.coverURL = stored.coverURL ?? summary.coverURL
                stored.url = stored.url ?? summary.url
                if stored != before { try stored.update(db) }
                return id
            }
            var record = MangaRecord(
                sourceID: sourceID, sourceMangaID: summary.id, title: summary.title,
                coverURL: summary.coverURL, url: summary.url)
            try record.insert(db)
            return record.id ?? db.lastInsertedRowID
        }
    }

    /// The source manga ids of a source's titles in the library, now and after every change;
    /// Browse marks them "In library".
    public func libraryMangaIDs(sourceID: String) -> AsyncValueObservation<Set<String>> {
        ValueObservation
            .tracking { db in
                try String.fetchSet(
                    db, sql: "SELECT sourceMangaID FROM manga WHERE sourceID = ? AND inLibrary = 1",
                    arguments: [sourceID])
            }
            .removeDuplicates()
            .values(in: writer)
    }
}
