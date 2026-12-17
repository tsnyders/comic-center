import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import GRDB
import Testing
@testable import YomiCore

@Test func openFileDatabaseInWALMode() throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("yomi-tests-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }

    let db = try AppDatabase.open(at: dir.appendingPathComponent("yomi.sqlite"))
    let (mode, version) = try db.writer.read { db in
        (try String.fetchOne(db, sql: "PRAGMA journal_mode")!,
         try String.fetchOne(db, sql: "SELECT sqlite_version()")!)
    }
    #expect(mode == "wal")
    #expect(version.hasPrefix("3."))
}

@Test func inMemoryDatabaseRoundTrip() throws {
    let db = try AppDatabase.inMemory()
    let value = try db.writer.write { db in
        try db.execute(sql: "CREATE TABLE t (v TEXT)")
        try db.execute(sql: "INSERT INTO t VALUES (?)", arguments: ["読み"])
        return try String.fetchOne(db, sql: "SELECT v FROM t")
    }
    #expect(value == "読み")
}

@Test func httpClientRejectsNon2xx() throws {
    let url = URL(string: "https://example.org/x")!
    let ok = HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil)!
    let missing = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
    try HTTPClient.validate(ok)
    #expect(throws: HTTPStatusError(status: 404, url: url)) { try HTTPClient.validate(missing) }
}
