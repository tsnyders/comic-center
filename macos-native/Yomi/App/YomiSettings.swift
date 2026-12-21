import Foundation
import Network
import os
import YomiCore

/// The Settings window's UserDefaults keys and defaults. Views bind with @AppStorage on these
/// keys; models read them through the accessors here.
enum YomiSettings {
    /// "auto" (each source's own direction) or a `MangaRecord.ReadingMode` raw value.
    static let readingModeKey = "readerDefaultMode"
    static let autoReadingMode = "auto"
    /// Two pages side by side in paged modes.
    static let spreadsKey = "readerSpreads"
    /// How paged modes size a page: a `PageScale` raw value. The strip always fits its width.
    static let pageScaleKey = "readerPageScale"
    /// Fit Height shows a whole page in a landscape window, as the reader did before the setting.
    static let defaultPageScale = PageScale.fitHeight
    /// Seconds without mouse movement before the reader's controls hide; 0 keeps them.
    static let chromeHideDelayKey = "readerChromeHideDelay"
    static let defaultChromeHideDelay = 2.5
    /// Check the library for new chapters at launch when the last check is old enough.
    static let autoUpdateKey = "libraryAutoUpdate"
    static let autoUpdateHoursKey = "libraryAutoUpdateHours"
    static let defaultAutoUpdateHours = 24
    /// Skip that check on a metered or Low Data network (a phone hotspot).
    static let skipMeteredKey = "libraryUpdateSkipMetered"
    /// When Update Library last finished, as seconds since 1970.
    static let lastLibraryUpdateKey = "libraryLastUpdate"
    /// Queue the chapters Update Library finds for library titles.
    static let autoDownloadNewKey = "downloadsAutoDownloadNew"
    /// Delete a read chapter's download once the reader moves on or closes.
    static let deleteAfterReadKey = "downloadsDeleteAfterRead"
    /// Chapters downloading at once, 1 to 3.
    static let chaptersAtOnceKey = "downloadsChaptersAtOnce"
    static let chaptersAtOnceRange = 1...3
    /// Browse offers 18+ sources; off by default. Library titles from them keep working either way.
    static let showsNSFWSourcesKey = "sourcesShowNSFW"

    /// Called once at launch so reads before the Settings window opens see the same defaults.
    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            readingModeKey: autoReadingMode,
            pageScaleKey: defaultPageScale.rawValue,
            chromeHideDelayKey: defaultChromeHideDelay,
            autoUpdateKey: true,
            autoUpdateHoursKey: defaultAutoUpdateHours,
            skipMeteredKey: true,
            chaptersAtOnceKey: 1,
        ])
    }

    /// The reader-wide direction, or nil to follow each source.
    static var preferredReadingMode: MangaRecord.ReadingMode? {
        UserDefaults.standard.string(forKey: readingModeKey).flatMap(MangaRecord.ReadingMode.init(rawValue:))
    }

    static var chromeHideDelay: Double {
        UserDefaults.standard.double(forKey: chromeHideDelayKey)
    }

    static var chaptersAtOnce: Int {
        let value = UserDefaults.standard.integer(forKey: chaptersAtOnceKey)
        return min(max(value, chaptersAtOnceRange.lowerBound), chaptersAtOnceRange.upperBound)
    }

    static var lastLibraryUpdate: Date? {
        get {
            let seconds = UserDefaults.standard.double(forKey: lastLibraryUpdateKey)
            return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
        }
        set { UserDefaults.standard.set(newValue?.timeIntervalSince1970, forKey: lastLibraryUpdateKey) }
    }
}

/// Network checks for the automatic library update.
enum NetworkCheck {
    /// True on a metered network (a phone hotspot) or with Low Data Mode on. A Mac is often on
    /// Ethernet, so this stands in for Android's "only on Wi-Fi".
    @concurrent
    nonisolated static func isMetered() async -> Bool {
        let monitor = NWPathMonitor()
        let answered = OSAllocatedUnfairLock(initialState: false)
        let metered = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            monitor.pathUpdateHandler = { path in
                let first = answered.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(returning: path.isExpensive || path.isConstrained) }
            }
            monitor.start(queue: DispatchQueue(label: "com.comiccenter.yomi.mac.network"))
        }
        monitor.cancel()
        return metered
    }
}
