import YomiCore

/// The sources the reader and Browse load from. They share one in-app browser: AllManga lists
/// its pages only inside a web page, and a Cloudflare check on AllManga or Asura Scans is
/// passed there once (in a panel if it does not clear by itself), then its cookie is reused.
@MainActor
enum OnlineSources {
    static let browser = WebBrowser()
    static let registry: SourceRegistry = {
        let clearance = CloudflareClearance(browser: browser)
        return SourceRegistry([
            MangaDexSource(),
            AllMangaSource(browser: browser, clearance: clearance),
            AsuraScansSource(clearance: clearance),
        ])
    }()
}
