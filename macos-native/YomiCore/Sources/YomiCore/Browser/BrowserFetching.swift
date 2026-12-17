import Foundation

/// A real browser for what plain HTTP cannot do: pages whose data only the
/// site's own JavaScript produces (AllManga's chapter pages) and, later,
/// Cloudflare clearance. The app provides a WKWebView implementation; YomiCore
/// only sees this protocol, so it builds without WebKit.
public protocol BrowserFetching: Sendable {
    /// The user agent the browser sends; plain requests reuse it so they
    /// match the cookies the browser earned.
    var userAgent: String { get }

    /// Loads `url` with `hookScript` injected at document start and returns the
    /// first message the page posts to the script channel `channel`, as JSON.
    /// `afterLoadScript` runs once the page has loaded and is clear of challenges.
    /// When the site shows a challenge and `interactive` is true, the browser is
    /// shown until the user clears it or cancels (`BrowserError.cancelled`).
    func capture(
        url: URL, hookScript: String, channel: String, afterLoadScript: String?,
        timeout: Duration, interactive: Bool
    ) async throws -> Data
}

public enum BrowserError: Error, Equatable, LocalizedError {
    /// The user closed the site check before it cleared.
    case cancelled
    /// No browser is available (tests, background work).
    case unavailable
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .cancelled: "The site check was cancelled."
        case .unavailable: "This source needs the in-app browser, which is unavailable here."
        case .timedOut: "The site took too long to respond."
        }
    }
}
