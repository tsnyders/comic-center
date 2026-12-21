import AppKit
import WebKit
import YomiCore

/// The WKWebView `BrowserFetching` for YomiCore: AllManga page capture and
/// Cloudflare clearance. Each request gets its own off-screen web view on the
/// shared default data store, so cookies it earns persist across launches.
/// A check that does not clear by itself within 8 s is shown in a panel when
/// the request is interactive; closing the panel cancels the request.
@MainActor
final class WebBrowser: BrowserFetching {
    nonisolated let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
        + "(KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    func capture(
        url: URL, hookScript: String, channel: String, afterLoadScript: String?,
        timeout: Duration, interactive: Bool
    ) async throws -> Data {
        guard channel.wholeMatch(of: /[A-Za-z_$][A-Za-z0-9_$]*/) != nil else {
            throw URLError(.badURL)
        }
        // Sources post with `window.<channel>.postMessage(text)`, the Android
        // JavaScript-channel shape; forward that to the WebKit handler.
        let bridge = """
        window.\(channel) = { postMessage: (m) => window.webkit.messageHandlers.\(channel).postMessage(String(m)) };
        """
        let page = Page(userAgent: userAgent, scripts: [bridge, hookScript], channel: channel, timeout: timeout)
        defer { page.close() }
        try await page.load(url)
        try await page.waitForClearance(interactive: interactive)
        if let afterLoadScript { try await page.run(afterLoadScript) }
        // SPA requests can raise a challenge after the first load.
        while true {
            if let message = try page.message() { return message }
            try await page.pause()
            if try await page.snapshot().challenged {
                try await page.waitForClearance(interactive: interactive)
            }
        }
    }

    func clearance(for url: URL, timeout: Duration, interactive: Bool) async throws -> String? {
        let page = Page(userAgent: userAgent, scripts: [], channel: nil, timeout: timeout)
        defer { page.close() }
        try await page.load(url)
        try await page.waitForClearance(interactive: interactive)
        return await page.cookieHeader(for: url)
    }
}

/// One request's web view, its deadline and, when shown, its panel.
@MainActor
private final class Page: NSObject, WKNavigationDelegate, WKScriptMessageHandler, NSWindowDelegate {
    private static let automaticClearance: Duration = .seconds(8)
    private static let pollInterval: Duration = .milliseconds(250)
    private static let snapshotScript = """
    const overlay = document.querySelector('.captcha-overlay--visible');
    const form = document.querySelector('#challenge-form, #cf-challenge-running, .cf-browser-verification');
    const text = overlay ? overlay.outerHTML : (document.body ? document.body.innerText : '');
    return (document.readyState === 'complete' ? '1' : '0') + document.title + '\\n' + text + (form ? ' cf-chl' : '');
    """

    let webView: WKWebView
    private let channel: String?
    private var panel: NSPanel?
    private var loading: CheckedContinuation<Void, any Error>?
    private var received: Data?
    private var failure: (any Error)?
    private var timer: Task<Void, Never>?

    init(userAgent: String, scripts: [String], channel: String?, timeout: Duration) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        for script in scripts {
            configuration.userContentController.addUserScript(
                WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: configuration)
        webView.customUserAgent = userAgent
        self.channel = channel
        super.init()
        webView.navigationDelegate = self
        if let channel {
            configuration.userContentController.add(self, name: channel)
        }
        timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.fail(BrowserError.timedOut)
        }
    }

    func load(_ url: URL) async throws {
        try check()
        try await withCheckedThrowingContinuation { continuation in
            loading = continuation
            webView.load(URLRequest(url: url))
        }
    }

    /// Waits for the page to load clear of a challenge, giving Cloudflare
    /// `automaticClearance` to pass by itself before asking the user.
    func waitForClearance(interactive: Bool) async throws {
        let automatic = ContinuousClock.now + Self.automaticClearance
        while ContinuousClock.now < automatic {
            let snapshot = try await snapshot()
            if snapshot.loaded && !snapshot.challenged { return }
            try await pause()
        }
        guard interactive else { throw BrowserError.timedOut }
        show()
        defer { hide() }
        while true {
            let snapshot = try await snapshot()
            if snapshot.loaded && !snapshot.challenged { return }
            try await pause()
        }
    }

    func snapshot() async throws -> (loaded: Bool, challenged: Bool) {
        try check()
        // Mid-navigation (a challenge redirecting) the script can fail; that is "not loaded yet".
        let result = try? await webView.callAsyncJavaScript(Self.snapshotScript, contentWorld: .page)
        let text = result as? String ?? ""
        return (text.hasPrefix("1"), Cloudflare.hasChallengeMarkers(String(text.dropFirst())))
    }

    func run(_ script: String) async throws {
        try check()
        _ = try await webView.callAsyncJavaScript(script, contentWorld: .page)
    }

    func pause() async throws {
        try await Task.sleep(for: Self.pollInterval)
        try check()
    }

    /// The first message posted to the channel, once one has arrived.
    func message() throws -> Data? {
        try check()
        return received
    }

    func cookieHeader(for url: URL) async -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies().filter {
            let domain = String($0.domain.lowercased().trimmingPrefix("."))
            return host == domain || host.hasSuffix("." + domain)
        }
        let header = HTTPCookie.requestHeaderFields(with: cookies)["Cookie"]
        return header?.isEmpty == false ? header : nil
    }

    func close() {
        timer?.cancel()
        hide()
        webView.stopLoading()
        webView.navigationDelegate = nil
        if let channel {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: channel)
        }
        fail(BrowserError.cancelled)
    }

    private func check() throws {
        if let failure { throw failure }
    }

    private func fail(_ error: any Error) {
        if failure == nil { failure = error }
        finishLoading(error)
    }

    private func finishLoading(_ error: (any Error)?) {
        // A challenge page replacing itself cancels the first navigation; keep waiting.
        if let error, (error as NSError).code == NSURLErrorCancelled { return }
        guard let loading else { return }
        self.loading = nil
        if let error { loading.resume(throwing: error) } else { loading.resume() }
    }

    private func show() {
        guard panel == nil else { return }
        let panel = NSPanel(
            contentRect: webView.frame, styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        panel.title = "Site check"
        panel.isReleasedWhenClosed = false
        panel.contentView = webView
        panel.delegate = self
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }

    private func hide() {
        guard let panel else { return }
        self.panel = nil
        panel.delegate = nil
        panel.contentView = nil
        panel.close()
    }

    // MARK: Delegates

    func windowWillClose(_ notification: Notification) {
        // The user closed the panel before the check cleared.
        panel = nil
        fail(BrowserError.cancelled)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finishLoading(nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finishLoading(error)
    }

    func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error
    ) {
        finishLoading(error)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard received == nil, let text = message.body as? String else { return }
        received = Data(text.utf8)
    }
}
