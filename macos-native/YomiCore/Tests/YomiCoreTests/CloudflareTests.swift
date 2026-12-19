import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import YomiCore

/// A browser that "clears" a check by handing back a fixed cookie.
private final class ClearingBrowser: BrowserFetching, @unchecked Sendable {
    let userAgent = "ClearingBrowser/1.0"
    let cookie: String?
    let error: (any Error)?
    private let solves = Locked<[(URL, Bool)]>([])

    init(cookie: String? = "cf_clearance=abc", error: (any Error)? = nil) {
        self.cookie = cookie
        self.error = error
    }

    var calls: [(URL, Bool)] { solves.withLock { $0 } }

    func capture(
        url: URL, hookScript: String, channel: String, afterLoadScript: String?,
        timeout: Duration, interactive: Bool
    ) async throws -> Data { throw BrowserError.unavailable }

    func clearance(for url: URL, timeout: Duration, interactive: Bool) async throws -> String? {
        solves.withLock { $0.append((url, interactive)) }
        try await Task.sleep(for: .milliseconds(20))
        if let error { throw error }
        return cookie
    }
}

private let challengePage = Data("<title>Just a moment...</title>".utf8)

/// Challenges every request until it carries the clearance cookie.
private func guarded(_ seen: Locked<[URLRequest]>, cookie: String = "cf_clearance=abc") -> HTTPClient.Transport {
    { request in
        seen.withLock { $0.append(request) }
        let cleared = request.value(forHTTPHeaderField: "Cookie") == cookie
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(
            url: url, statusCode: cleared ? 200 : 403, httpVersion: nil, headerFields: nil))
        return (cleared ? Data("ok".utf8) : challengePage, response)
    }
}

@Test func challengeDetection() throws {
    let url = try #require(URL(string: "https://example.com"))
    func response(_ status: Int, _ headers: [String: String] = [:]) throws -> HTTPURLResponse {
        try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
    }
    #expect(Cloudflare.isChallenge(try response(403), body: challengePage))
    #expect(Cloudflare.isChallenge(try response(503, ["cf-mitigated": "challenge"]), body: Data()))
    #expect(!Cloudflare.isChallenge(try response(403), body: Data("Forbidden".utf8)))
    #expect(!Cloudflare.isChallenge(try response(200), body: challengePage))
}

@Test func challengeIsClearedOnceAndCookieReused() async throws {
    let seen = Locked<[URLRequest]>([])
    let browser = ClearingBrowser()
    let clearance = CloudflareClearance(browser: browser)
    let client = HTTPClient(userAgent: "Source/1.0", clearance: clearance, transport: guarded(seen))
    let url = try #require(URL(string: "https://madara.example/manga/x"))

    async let first = client.data(for: URLRequest(url: url))
    async let second = client.data(for: URLRequest(url: url))
    #expect(try await [first, second] == [Data("ok".utf8), Data("ok".utf8)])
    #expect(browser.calls.count == 1)
    #expect(browser.calls.first?.1 == true)

    // Later requests to the host carry the cookie and the browser's user agent at once.
    _ = try await client.data(for: URLRequest(url: url.appendingPathComponent("1")))
    let last = try #require(seen.withLock { $0.last })
    #expect(last.value(forHTTPHeaderField: "User-Agent") == "ClearingBrowser/1.0")
    #expect(browser.calls.count == 1)
}

@Test func failedClearanceThrowsSiteCheck() async throws {
    let url = try #require(URL(string: "https://madara.example/"))
    let seen = Locked<[URLRequest]>([])

    let plain = HTTPClient(transport: guarded(seen))
    await #expect(throws: SiteCheckRequired.self) { try await plain.data(for: URLRequest(url: url)) }

    let cancelled = CloudflareClearance(browser: ClearingBrowser(error: BrowserError.cancelled), interactive: false)
    let client = HTTPClient(clearance: cancelled, transport: guarded(seen))
    do {
        _ = try await client.data(for: URLRequest(url: url))
        Issue.record("expected SiteCheckRequired")
    } catch let error as SiteCheckRequired {
        #expect(error.underlying as? BrowserError == .cancelled)
    }

    // A cookie that does not clear the check is dropped, not reused.
    let stale = CloudflareClearance(browser: ClearingBrowser(cookie: "cf_clearance=old"))
    let staleClient = HTTPClient(clearance: stale, transport: guarded(seen))
    await #expect(throws: SiteCheckRequired.self) { try await staleClient.data(for: URLRequest(url: url)) }
    #expect(await stale.cookie(for: url) == nil)
}

@Test func imageRequestsCarryTheClearanceOfTheirHostOrParentDomain() async throws {
    let browser = ClearingBrowser()
    let clearance = CloudflareClearance(browser: browser, interactive: false)
    #expect(await clearance.timeout == .seconds(90))
    let seen = Locked<[URLRequest]>([])
    let transport = guarded(seen)
    let page = try #require(URL(string: "https://cdn.madara.example/1.webp"))
    var request = URLRequest(url: page)
    request.setValue("Source/1.0", forHTTPHeaderField: "User-Agent")
    request.setValue("https://madara.example/", forHTTPHeaderField: "Referer")

    // No clearance yet: the check fails at once, without the browser, for Verify in Browser.
    do {
        _ = try await HTTPClient.image(request, clearance: clearance, transport: transport)
        Issue.record("expected SiteCheckRequired")
    } catch let error as SiteCheckRequired {
        #expect(error.url == page)
        #expect(error.errorDescription == SiteCheckRequired.message)
    }
    #expect(browser.calls.isEmpty)

    // Verify in Browser shows the panel even on a background clearance; the site's cookie
    // then covers its image host, with the browser's user agent and the source's other headers.
    try await clearance.verify(try #require(URL(string: "https://madara.example/manga/x")))
    #expect(browser.calls.map { (call: (URL, Bool)) -> Bool in call.1 } == [true])
    let (data, _) = try await HTTPClient.image(request, clearance: clearance, transport: transport)
    #expect(data == Data("ok".utf8))
    let sent = try #require(seen.withLock { $0.last })
    #expect(sent.value(forHTTPHeaderField: "Cookie") == "cf_clearance=abc")
    #expect(sent.value(forHTTPHeaderField: "User-Agent") == "ClearingBrowser/1.0")
    #expect(sent.value(forHTTPHeaderField: "Referer") == "https://madara.example/")

    // Other hosts get nothing; a plain non-2xx is an HTTP error, not a site check.
    let other = await clearance.authorize(URLRequest(url: try #require(URL(string: "https://example.org/a.jpg"))))
    #expect(other.value(forHTTPHeaderField: "Cookie") == nil)
    let notFound: HTTPClient.Transport = { request in
        (Data(), try #require(HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)))
    }
    await #expect(throws: HTTPStatusError(status: 404, url: page)) {
        _ = try await HTTPClient.image(request, clearance: clearance, transport: notFound)
    }
}
