import Foundation
import GRDB

/// A source's stored preferences, read at request time so changes apply at once.
/// Without a database (tests, previews) every read returns its default.
public struct SourceSettings: Sendable {
    public let sourceID: String
    let database: AppDatabase?

    public init(sourceID: String, database: AppDatabase?) {
        self.sourceID = sourceID
        self.database = database
    }

    public func bool(_ key: String, default fallback: Bool) -> Bool { read(key) ?? fallback }
    public func string(_ key: String, default fallback: String) -> String { read(key) ?? fallback }
    public func strings(_ key: String, default fallback: [String]) -> [String] { read(key) ?? fallback }

    public func set<T: Encodable>(_ key: String, _ value: T) throws {
        guard let database else { return }
        let json = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        try database.writer.write { db in
            try SourceSettingRecord(sourceID: sourceID, key: key, value: json).upsert(db)
        }
    }

    /// A setting is never worth failing a request over: unreadable values fall back.
    private func read<T: Decodable>(_ key: String) -> T? {
        guard let database,
              let json = try? database.writer.read({ db in
                  try String.fetchOne(
                      db, sql: "SELECT value FROM source_setting WHERE sourceID = ? AND key = ?",
                      arguments: [sourceID, key])
              })
        else { return nil }
        return try? JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
}
