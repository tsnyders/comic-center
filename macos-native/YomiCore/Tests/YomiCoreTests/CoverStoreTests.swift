import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import Testing
@testable import YomiCore

@Test func mangaDexCoversUseTheThumbnailAndIdentifyTheClient() {
    let original = URL(string: "https://uploads.mangadex.org/covers/abc/file.jpg")!
    let request = Covers.request(for: original, source: MangaDexSource())
    #expect(request.url?.absoluteString == "https://uploads.mangadex.org/covers/abc/file.jpg.512.jpg")
    #expect(request.value(forHTTPHeaderField: "User-Agent") == "Yomi (macOS)")
    #expect(request.value(forHTTPHeaderField: "Referer") == nil)

    let thumb = URL(string: "https://uploads.mangadex.org/covers/abc/file.jpg.256.jpg")!
    #expect(Covers.request(for: thumb, source: MangaDexSource()).url == thumb)
    let other = URL(string: "https://example.org/covers/x.jpg")!
    #expect(Covers.mangaDexThumbnail(other) == other)
}

@Test func coverRequestsCarryTheSourceHeaders() {
    let url = URL(string: "https://gg.asuracomic.net/cover.webp")!
    let asura = Covers.request(for: url, source: AsuraScansSource())
    #expect(asura.value(forHTTPHeaderField: "Referer") == "https://asurascans.com/")
    #expect(asura.value(forHTTPHeaderField: "User-Agent") == AsuraScansSource.userAgent)

    let unknown = Covers.request(for: url, source: nil)
    #expect(unknown.value(forHTTPHeaderField: "User-Agent") == "Yomi (macOS)")
}

@Test func cacheKeysAreStableAndDistinct() {
    let a = Covers.cacheKey(for: URL(string: "https://example.org/a.jpg")!)
    #expect(a == Covers.cacheKey(for: URL(string: "https://example.org/a.jpg")!))
    #expect(a != Covers.cacheKey(for: URL(string: "https://example.org/b.jpg")!))
    #expect(a.count == 16)
}

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "covers-\(UUID().uuidString)", directoryHint: .isDirectory)
}

@Test func coverStoreKeepsDownloadsOnDisk() async throws {
    let calls = Mutex(0)
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CoverStore(directory: directory) { _ in
        calls.withLock { $0 += 1 }
        return Data([1, 2, 3])
    }
    let request = URLRequest(url: URL(string: "https://example.org/a.jpg")!)
    #expect(try await store.data(for: request) == Data([1, 2, 3]))
    #expect(try await store.data(for: request) == Data([1, 2, 3]))
    #expect(calls.withLock { $0 } == 1)

    // A new store over the same folder (next launch) reads the file.
    let again = CoverStore(directory: directory) { _ in throw URLError(.notConnectedToInternet) }
    #expect(try await again.data(for: request) == Data([1, 2, 3]))

    try store.removeAll()
    await #expect(throws: URLError.self) { try await again.data(for: request) }
}

@Test func coverStoreDoesNotCacheEmptyOrFailedDownloads() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CoverStore(directory: directory) { _ in Data() }
    let request = URLRequest(url: URL(string: "https://example.org/a.jpg")!)
    await #expect(throws: URLError.self) { try await store.data(for: request) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
}

@Test func downloadGateLimitsConcurrencyAndDropsCancelledWaiters() async throws {
    let gate = DownloadGate(limit: 2)
    try await gate.acquire()
    try await gate.acquire()
    #expect(await gate.activeCount == 2)

    let waiter = Task { try await gate.acquire() }
    while await gate.waitingCount == 0 { await Task.yield() }
    waiter.cancel()
    await #expect(throws: CancellationError.self) { try await waiter.value }
    #expect(await gate.waitingCount == 0)

    let next = Task { try await gate.acquire() }
    while await gate.waitingCount == 0 { await Task.yield() }
    await gate.release() // hands the slot to `next`
    try await next.value
    #expect(await gate.activeCount == 2)
    await gate.release()
    await gate.release()
    #expect(await gate.activeCount == 0)
}

@Test func coverStoreTrimsLeastRecentlyUsedFirst() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CoverStore(directory: directory, maxDiskBytes: 250) { _ in Data(repeating: 7, count: 100) }
    let urls = ["a", "b", "c"].map { URL(string: "https://example.org/\($0).jpg")! }
    for (i, url) in urls.enumerated() {
        _ = try await store.data(for: URLRequest(url: url))
        // a is oldest, then b, then c.
        let file = directory.appending(path: Covers.cacheKey(for: url)).path
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(i) * 1000)], ofItemAtPath: file)
    }
    #expect(store.diskUsage() == 300)

    // Reading a counts as a use: b becomes the least recently used.
    _ = try await store.data(for: URLRequest(url: urls[0]))
    try store.trim()
    #expect(store.diskUsage() == 200)
    let left = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
    #expect(left == [Covers.cacheKey(for: urls[0]), Covers.cacheKey(for: urls[2])])

    // Clear Cache uses the same trim.
    try store.removeAll()
    #expect(store.diskUsage() == 0)
}

@Test func coverStoreTrimsItselfAfterEnoughDownloads() async throws {
    let directory = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = CoverStore(directory: directory, maxDiskBytes: 10 * 10) { _ in Data(repeating: 1, count: 10) }
    for n in 0..<CoverStore.trimInterval {
        _ = try await store.data(for: URLRequest(url: URL(string: "https://example.org/\(n).jpg")!))
    }
    #expect(store.diskUsage() <= 100)
}
