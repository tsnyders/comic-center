import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Cover requests: the source's image headers, and MangaDex's thumbnail rules.
public enum Covers {
    /// Sent when the source sets no User-Agent of its own.
    static let fallbackUserAgent = "Yomi (macOS)"

    /// The request for a title's cover. `source` is nil for titles from an unknown source.
    public static func request(for url: URL, source: (any MangaSource)?) -> URLRequest {
        let url = mangaDexThumbnail(url)
        var request = source?.imageRequest(for: url) ?? URLRequest(url: url)
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(fallbackUserAgent, forHTTPHeaderField: "User-Agent")
        }
        request.timeoutInterval = 30
        return request
    }

    /// MangaDex serves covers from uploads.mangadex.org and asks clients to use the
    /// `.256.jpg` / `.512.jpg` thumbnails instead of the original file. Backups often
    /// carry the original, so ask for the 512 thumbnail (enough for a 2x grid cell).
    static func mangaDexThumbnail(_ url: URL) -> URL {
        guard url.host == "uploads.mangadex.org", url.path.hasPrefix("/covers/") else { return url }
        let path = url.path
        if path.hasSuffix(".256.jpg") || path.hasSuffix(".512.jpg") { return url }
        return URL(string: url.absoluteString + ".512.jpg") ?? url
    }

    /// A stable file name for a cover URL (64-bit FNV-1a of the URL, in hex).
    public static func cacheKey(for url: URL) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in url.absoluteString.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }
}

/// Cover bytes: from the disk cache, else downloaded (a few at a time) and stored.
/// Decoding and the memory cache belong to the app.
public final class CoverStore: Sendable {
    public typealias Fetch = @Sendable (URLRequest) async throws -> Data

    /// Caches/Yomi/covers in the app.
    public let directory: URL
    private let gate: DownloadGate
    private let fetch: Fetch

    public convenience init(directory: URL, maxConcurrentDownloads: Int = 6, session: URLSession = .shared) {
        self.init(
            directory: directory, maxConcurrentDownloads: maxConcurrentDownloads, fetch: Self.fetch(with: session))
    }

    /// Downloads with `session`; a non-2xx answer throws `HTTPStatusError`.
    static func fetch(with session: URLSession) -> Fetch {
        { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard (200..<300).contains(http.statusCode) else {
                throw HTTPStatusError(status: http.statusCode, url: request.url)
            }
            return data
        }
    }

    public init(directory: URL, maxConcurrentDownloads: Int = 6, fetch: @escaping Fetch) {
        self.directory = directory
        self.gate = DownloadGate(limit: maxConcurrentDownloads)
        self.fetch = fetch
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// The cover's bytes. Throws when the download fails or the task is cancelled
    /// (a card scrolled away) while it waits for a download slot.
    public func data(for request: URLRequest) async throws -> Data {
        guard let url = request.url else { throw URLError(.badURL) }
        let file = directory.appending(path: Covers.cacheKey(for: url), directoryHint: .notDirectory)
        if let cached = try? Data(contentsOf: file), !cached.isEmpty { return cached }

        try await gate.acquire()
        let data: Data
        do {
            data = try await fetch(request)
        } catch {
            await gate.release()
            throw error
        }
        await gate.release()
        guard !data.isEmpty else { throw URLError(.zeroByteResource) }
        try? data.write(to: file, options: .atomic)
        return data
    }

    /// Deletes every cached cover file.
    public func removeAll() throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files { try FileManager.default.removeItem(at: file) }
    }
}

/// A counting semaphore for downloads. Waiters are served in order; a cancelled
/// waiter leaves the queue at once, so scrolled-away cards do not hold slots.
actor DownloadGate {
    private let limit: Int
    private var running = 0
    private var waiters: [(id: Int, continuation: CheckedContinuation<Void, any Error>)] = []
    private var nextID = 0

    init(limit: Int) {
        self.limit = max(limit, 1)
    }

    func acquire() async throws {
        try Task.checkCancellation()
        if running < limit {
            running += 1
            return
        }
        let id = nextID
        nextID += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append((id, continuation))
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    /// Hands the slot to the next waiter, or frees it.
    func release() {
        if waiters.isEmpty {
            running = max(running - 1, 0)
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    private func cancel(_ id: Int) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    var activeCount: Int { running }
    var waitingCount: Int { waiters.count }
}
