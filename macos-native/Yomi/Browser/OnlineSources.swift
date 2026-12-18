import YomiCore

/// The sources the reader and Browse load from. They share one in-app browser: AllManga lists
/// its pages only inside a web page, and a Cloudflare check on any of them is
/// passed there once (in a panel if it does not clear by itself), then its cookie is reused.
@MainActor
enum OnlineSources {
    /// MangaDex: Browse opens on it.
    nonisolated static let defaultID = "mangadex_en_v5"
    static let browser = WebBrowser()
    /// The library database, set by AppModel before the registry is first used, so MangaDex
    /// reads the preferences edited in Settings > Sources.
    static var database: AppDatabase?
    static let registry: SourceRegistry = {
        let clearance = CloudflareClearance(browser: browser)
        return SourceRegistry([
            MangaDexSource(database: database),
            AllMangaSource(browser: browser, clearance: clearance),
            AsuraScansSource(clearance: clearance),
            DemonicScansSource(clearance: clearance),
            MangaTaroSource(clearance: clearance),
            MangaPillSource(clearance: clearance),
            MangaThemesiaSource(site: .thunderScans, clearance: clearance),
        ])
    }()
}
