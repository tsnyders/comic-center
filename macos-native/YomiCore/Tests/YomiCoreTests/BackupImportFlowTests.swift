import Foundation
import Testing
@testable import YomiCore

@Test func plainBackupFlowImportsWithoutPassphrase() async throws {
    let db = try AppDatabase.inMemory()
    var flow = BackupImportFlow()
    #expect(!flow.isPresenting)
    let plain = flow.fileLoaded(try Fixture.data("backup/backup_plain.json"))
    let job = try #require(plain)
    #expect(flow.phase == .importing && job.passphrase == nil)
    flow.dismiss() // cannot close while importing
    #expect(flow.phase == .importing)

    flow.finished(await job.run(on: db))
    guard case .finished(let summary) = flow.phase else { Issue.record("\(flow.phase)"); return }
    #expect(summary.mangaCount == 2 && summary.readChapterCount == 1 && summary.categories.count == 3)
    #expect(try db.libraryCount() == 2)
    flow.dismiss()
    #expect(flow.phase == .idle)
}

@Test func encryptedBackupFlowAsksAgainAfterWrongPassphrase() async throws {
    let db = try AppDatabase.inMemory()
    var flow = BackupImportFlow()
    let locked = flow.fileLoaded(try Fixture.data("backup/backup_encrypted.json"))
    #expect(locked == nil && flow.phase == .passphrase(retry: false))
    let empty = flow.passphraseEntered("")
    #expect(empty == nil)

    let wrongJob = flow.passphraseEntered("battery staple")
    let wrong = try #require(wrongJob)
    flow.finished(await wrong.run(on: db))
    #expect(flow.phase == .passphrase(retry: true))

    let rightJob = flow.passphraseEntered("correct horse")
    let right = try #require(rightJob)
    flow.finished(await right.run(on: db))
    guard case .finished(let summary) = flow.phase else { Issue.record("\(flow.phase)"); return }
    #expect(summary.mangaCount == 2)
}

@Test func failedFlowShowsTheImportersMessage() async throws {
    let db = try AppDatabase.inMemory()
    var flow = BackupImportFlow()
    let sealed = Data(#"{"enc":true,"iv":"AAAAAAAAAAAAAAAAAAAAAA==","data":"AAAA"}"#.utf8)
    let sealedJob = flow.fileLoaded(sealed)
    let job = try #require(sealedJob)
    flow.finished(await job.run(on: db))
    #expect(flow.phase == .failed(try #require(BackupError.legacyEncrypted.errorDescription)))

    // Cancelling at the passphrase forgets the file.
    flow.dismiss()
    _ = flow.fileLoaded(try Fixture.data("backup/backup_encrypted.json"))
    flow.dismiss()
    let afterCancel = flow.passphraseEntered("correct horse")
    #expect(flow.phase == .idle && afterCancel == nil)

    flow.fileFailed(CocoaError(.fileReadNoPermission))
    guard case .failed = flow.phase else { Issue.record("\(flow.phase)"); return }
}
