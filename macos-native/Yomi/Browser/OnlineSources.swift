import YomiCore

/// The sources the reader and Browse load from. They share one in-app browser: AllManga lists
/// its pages only inside a web page, and a Cloudflare check on any of them is
/// passed there once (in a panel if it does not clear by itself), then its cookie is reused,
/// by page requests and by image downloads (covers, reader pages, chapter downloads) alike.
@MainActor
enum OnlineSources {
    /// MangaDex: Browse opens on it.
    nonisolated static let defaultID = "mangadex_en_v5"
    static let browser = WebBrowser()
    /// Cloudflare cookies per host; Verify in Browser (`clearance.verify`) earns them on request.
    static let clearance = CloudflareClearance(browser: browser)
    /// The library database, set by AppModel before the registry is first used, so MangaDex
    /// reads the preferences edited in Settings > Sources.
    static var database: AppDatabase?
    static let registry = SourceRegistry(sources(browser: browser, clearance: clearance, database: database))

    /// The sources Browse shows, honouring "Show 18+ sources".
    static func browsable(showingNSFW: Bool) -> [any MangaSource] {
        registry.browsable(showingNSFW: showingNSFW)
    }

    /// Browse's stored source when it is still shown, else the default.
    static func browseSourceID(_ stored: String, showingNSFW: Bool) -> String {
        browsable(showingNSFW: showingNSFW).contains { $0.id == stored } ? stored : defaultID
    }

    /// Every source the app has, in Browse's order: register a new source here only.
    /// Without a browser and clearance they still answer names and image headers.
    nonisolated static func sources(
        browser: WebBrowser?, clearance: CloudflareClearance?, database: AppDatabase?
    ) -> [any MangaSource] {
        [
            MangaDexSource(database: database),
            AllMangaSource(browser: browser, clearance: clearance),
            AsuraScansSource(clearance: clearance),
            DemonicScansSource(clearance: clearance),
            MangaTaroSource(clearance: clearance),
            MangaPillSource(clearance: clearance),
            MangaThemesiaSource(site: .thunderScans, clearance: clearance),
            MadaraSource(site: .manhuaPlus, clearance: clearance),
            MadaraSource(site: .manhwaTop, clearance: clearance),
            MadaraSource(site: .toonily, clearance: clearance),
            MangakakalotSource(site: .mangakakalot, clearance: clearance),
            MangakakalotSource(site: .natoManga, clearance: clearance),
            WeebCentralSource(clearance: clearance),
            FlameComicsSource(clearance: clearance),
            WebtoonsSource(clearance: clearance),
            MangaTownSource(clearance: clearance),
        ]
    }
}
