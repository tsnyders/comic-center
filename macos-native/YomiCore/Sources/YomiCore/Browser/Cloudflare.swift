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
public struct SiteCheckRequired: Error, LocalizedError {
    public let url: URL?
    /// Why clearance failed (`BrowserError.cancelled`, …); nil when no browser was tried.
    public let underlying: (any Error)?

    public var errorDescription: String? {
        "Open this title once in the reader to pass the site check."
    }
}

/// Cookies a browser earned per host, shared by every `HTTPClient` given it.
/// Concurrent challenges for one host open the browser once.
public actor CloudflareClearance {
    let browser: any BrowserFetching
    /// False for background work: a check that does not clear by itself fails.
    let interactive: Bool
    let timeout: Duration
    private var cookies: [String: String] = [:]
    private var solving: [String: Task<String?, any Error>] = [:]

    public init(browser: any BrowserFetching, interactive: Bool = true, timeout: Duration = .seconds(30)) {
        self.browser = browser
        self.interactive = interactive
        self.timeout = timeout
    }

    public nonisolated var userAgent: String { browser.userAgent }

    func cookie(for url: URL) -> String? {
        url.host.flatMap { cookies[$0.lowercased()] }
    }

    /// Runs the browser check for `url`'s host and stores the cookie it earned.
    func solve(_ url: URL) async throws -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        if let pending = solving[host] { return try await pending.value }
        let task = Task { [browser, timeout, interactive] in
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
