import os
import SwiftUI
import YomiCore

private let verifyLog = Logger(subsystem: "com.comiccenter.yomi.mac", category: "browser")

/// Shown with a `SiteCheckRequired` error: opens the site check in the browser panel and,
/// once it clears, runs `retry`, whose requests then carry the cookie it earned.
struct VerifyInBrowserButton: View {
    /// The URL whose check failed; nil does nothing.
    let url: () async -> URL?
    let retry: () -> Void
    @State private var isVerifying = false

    var body: some View {
        Button(isVerifying ? "Verifying…" : "Verify in Browser") {
            isVerifying = true
            Task {
                defer { isVerifying = false }
                guard let url = await url() else { return }
                do {
                    try await OnlineSources.clearance.verify(url)
                    verifyLog.info("Site check passed for \(url.host ?? "", privacy: .public)")
                    retry()
                } catch {
                    verifyLog.error("Site check for \(url.host ?? "", privacy: .public) failed: \(String(describing: error), privacy: .public)")
                }
            }
        }
        .disabled(isVerifying)
        .help("Open the site’s check in a browser window, then try again")
    }
}
