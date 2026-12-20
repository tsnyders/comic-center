import AppKit
import AuthenticationServices
import YomiCore

/// Google's sign-in page in the system web sheet (ASWebAuthenticationSession), sharing the
/// browser's cookies so a signed-in Google account is offered. Returns the callback URL.
@MainActor
enum WebSignIn {
    /// The running session and its anchor, kept alive until the sheet closes.
    private static var current: (session: ASWebAuthenticationSession, anchor: Anchor)?

    struct CouldNotStart: LocalizedError {
        var errorDescription: String? { "The Google sign-in sheet couldn’t open. Try again." }
    }

    static func run(_ url: URL, callbackScheme: String) async throws -> URL {
        defer { current = nil }
        let anchor = Anchor(window: NSApp.keyWindow)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, any Error>) in
            // @Sendable: AuthenticationServices calls this on its own XPC queue. Without it the
            // closure inherits @MainActor from this enum, and Swift 6 traps when it runs off main.
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(callbackScheme)) { @Sendable callback, error in
                if let callback {
                    continuation.resume(returning: callback)
                } else {
                    continuation.resume(throwing: error ?? ASWebAuthenticationSessionError(.canceledLogin))
                }
            }
            session.presentationContextProvider = anchor
            session.prefersEphemeralWebBrowserSession = false
            current = (session, anchor)
            if !session.start() { continuation.resume(throwing: CouldNotStart()) }
        }
    }

    /// The sheet attaches to the window that was key when Connect was clicked (Settings).
    @MainActor
    private final class Anchor: NSObject, ASWebAuthenticationPresentationContextProviding {
        let window: NSWindow?
        init(window: NSWindow?) { self.window = window }

        nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
            MainActor.assumeIsolated { window ?? NSApp.keyWindow ?? ASPresentationAnchor() }
        }
    }
}
