import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Chapter page images for the reader: the source's image headers, a few downloads at a
/// time. Nothing is stored here; the app's URL session keeps a bounded cache, and the
/// reader decodes and drops pages around the one on screen.
public final class PageDownloader: Sendable {
    public typealias Fetch = CoverStore.Fetch

    private let gate: DownloadGate
    private let fetch: Fetch

    public convenience init(maxConcurrentDownloads: Int = 4, session: URLSession) {
        self.init(maxConcurrentDownloads: maxConcurrentDownloads, fetch: CoverStore.fetch(with: session))
    }

    public init(maxConcurrentDownloads: Int = 4, fetch: @escaping Fetch) {
        gate = DownloadGate(limit: maxConcurrentDownloads)
        self.fetch = fetch
    }

    /// The request for a page: the source's image headers, a User-Agent if it sets none.
    public static func request(for url: URL, source: (any MangaSource)?) -> URLRequest {
        var request = source?.imageRequest(for: url) ?? URLRequest(url: url)
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(Covers.fallbackUserAgent, forHTTPHeaderField: "User-Agent")
        }
        request.timeoutInterval = 60
        return request
    }

    /// The page's bytes. Throws when the download fails, returns nothing, or the task is
    /// cancelled (the page left the reader's window) while it waits for a slot.
    public func data(for url: URL, source: (any MangaSource)?) async throws -> Data {
        try await gate.acquire()
        let result: Result<Data, any Error>
        do {
            result = .success(try await fetch(Self.request(for: url, source: source)))
        } catch {
            result = .failure(error)
        }
        await gate.release()
        let data = try result.get()
        guard !data.isEmpty else { throw URLError(.zeroByteResource) }
        return data
    }
}

extension HTTPStatusError: LocalizedError {
    public var errorDescription: String? {
        switch status {
        case 401, 403: "The site refused the request (HTTP \(status))."
        case 404, 410: "The site no longer has this (HTTP \(status))."
        case 429: "The site is rate limiting requests (HTTP 429). Try again shortly."
        case 500...: "The site had a problem (HTTP \(status))."
        default: "The site answered HTTP \(status)."
        }
    }
}
