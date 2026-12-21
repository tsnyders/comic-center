import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Recognises Cloudflare challenge responses (as the Dart engine's
/// `cloudflare_challenge.dart` does) and earns clearance through a browser.
public enum Cloudflare {
    /// Markers of a Cloudflare page or the captcha skin some sources use.
    public static func hasChallengeMarkers(_ text: String) -> Bool {
        let body = text.lowercased()
        return ["just a moment", "cf-chl", "challenge-platform", "captcha-overlay--visible"]
            .contains { body.contains($0) }
    }

    /// A challenge rather than an ordinary 403/503.
    static func isChallenge(_ response: HTTPURLResponse, body: Data) -> Bool {
        guard response.statusCode == 403 || response.statusCode == 503 else { return false }
        if response.value(forHTTPHeaderField: "cf-mitigated")?.lowercased().contains("challenge") == true {
            return true
        }
        return hasChallengeMarkers(String(decoding: body, as: UTF8.self))
    }
}

/// The site answered with a Cloudflare check that could not be cleared.
/// The app offers Verify in Browser (`CloudflareClearance.verify`) wherever it shows this.
public struct SiteCheckRequired: Error, LocalizedError {
    public let url: URL?
    /// Why clearance failed (`BrowserError.cancelled`, …); nil when no browser was tried.
    public let underlying: (any Error)?

    /// The text shown for this error; downloads store it, so the app tells it apart by it.
    public static let message = "The site wants a browser check first. Choose Verify in Browser."

    public var errorDescription: String? { Self.message }
}

/// Cookies a browser earned per host, shared by every `HTTPClient` given it and by image
/// downloads. Concurrent challenges for one host open the browser once.
public actor CloudflareClearance {
    let browser: any BrowserFetching
    /// False for background work: a check that does not clear by itself fails.
    let interactive: Bool
    let timeout: Duration
    private var cookies: [String: String] = [:]
    private var solving: [String: Task<String?, any Error>] = [:]

    /// `timeout` covers the whole check, so a person has time to solve a Turnstile by hand.
    public init(browser: any BrowserFetching, interactive: Bool = true, timeout: Duration = .seconds(90)) {
        self.browser = browser
        self.interactive = interactive
        self.timeout = timeout
    }

    public nonisolated var userAgent: String { browser.userAgent }

    /// The cookie earned for `url`'s host, else for a parent domain: Cloudflare sets
    /// `cf_clearance` on the site's domain, so an image host like cdn.site.com shares site.com's.
    func cookie(for url: URL) -> String? {
        guard var host = url.host?.lowercased() else { return nil }
        while true {
            if let cookie = cookies[host] { return cookie }
            guard let dot = host.firstIndex(of: "."), host[host.index(after: dot)...].contains(".") else { return nil }
            host = String(host[host.index(after: dot)...])
        }
    }

    /// `request` with the clearance cookie and the browser's user agent, when its host has a clearance.
    public func authorize(_ request: URLRequest) -> URLRequest {
        guard let url = request.url, let cookie = cookie(for: url) else { return request }
        var request = request
        apply(cookie, to: &request)
        return request
    }

    /// Clearance cookies only work with the user agent that earned them.
    nonisolated func apply(_ cookie: String, to request: inout URLRequest) {
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    }

    /// Verify in Browser: runs the check for `url` with the panel allowed, even on a
    /// background clearance, and keeps the cookie for later requests. Throws
    /// `BrowserError.cancelled` when the person closes the panel.
    public func verify(_ url: URL) async throws {
        _ = try await solve(url, interactive: true)
    }

    /// Runs the browser check for `url`'s host and stores the cookie it earned.
    func solve(_ url: URL, interactive: Bool? = nil) async throws -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        if let pending = solving[host] { return try await pending.value }
        let interactive = interactive ?? self.interactive
        let task = Task { [browser, timeout] in
            try await browser.clearance(for: url, timeout: timeout, interactive: interactive)
        }
        solving[host] = task
        defer { solving[host] = nil }
        let cookie = try await task.value
        cookies[host] = cookie
        return cookie
    }

    func forget(_ url: URL) {
        if let host = url.host?.lowercased() { cookies[host] = nil }
    }
}
