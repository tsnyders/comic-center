import Foundation
import ImageIO
import SwiftUI
import YomiCore

/// A decoded cover. CGImage is immutable, so sharing it across threads is safe.
final class CoverBitmap: @unchecked Sendable {
    let image: CGImage

    init(_ image: CGImage) {
        self.image = image
    }

    /// Bytes held in memory, for the cache's cost limit.
    var cost: Int { image.bytesPerRow * image.height }
}

extension SourceRegistry {
    /// `OnlineSources`' sources without the browser, usable off the main actor. Used for names
    /// and image headers; loading goes through `OnlineSources.registry`.
    static let app = SourceRegistry(OnlineSources.sources(browser: nil, clearance: nil, database: nil))

    /// The display name of a source id; titles from unmapped Tachiyomi sources have none.
    static func name(of sourceID: String) -> String {
        app[sourceID]?.name ?? "Unknown source"
    }
}

/// Covers for the whole app: memory cache → disk cache (Caches/Yomi/covers) → download
/// with the source's image headers (and the Cloudflare cookie for hosts that passed a site
/// check), at most six at a time. Decoding happens off the main
/// actor and downsamples to a grid-sized thumbnail, so memory stays bounded however
/// large the library is.
final class CoverPipeline: Sendable {
    static let shared = CoverPipeline()

    /// About 100 covers at 400×600; NSCache also drops entries under memory pressure.
    private static let memoryLimit = 96 * 1024 * 1024
    /// Longest side of a decoded cover in pixels: a 200pt card at 2x is 400×600.
    private static let maxPixelSize = 600

    private let store: CoverStore
    private let memory = MemoryCache(costLimit: memoryLimit)

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        store = CoverStore(directory: caches.appending(path: "Yomi/covers", directoryHint: .isDirectory)) { request in
            let clearance = await OnlineSources.clearance
            return try await CoverStore.fetch(with: .shared, clearance: clearance)(request)
        }
        // The store trims itself as it writes; this catches a cache left over the cap.
        Task.detached(priority: .background) { [store] in try? store.trim() }
    }

    /// Bytes the cover files take on disk (capped at `CoverStore.defaultMaxDiskBytes`).
    func diskUsage() -> Int {
        store.diskUsage()
    }

    /// Settings > Clear Cache: drops every cover from disk and memory; they download again.
    func removeAll() throws {
        memory.removeAll()
        try store.removeAll()
    }

    /// A cover already in memory; cheap enough to call while building a cell.
    func cached(_ url: URL) -> CoverBitmap? {
        memory[url]
    }

    /// Loads, decodes and caches a cover; nil when it cannot be fetched or decoded,
    /// or when the cell went away first.
    @concurrent
    func load(_ url: URL, sourceID: String) async -> CoverBitmap? {
        if let hit = memory[url] { return hit }
        let request = Covers.request(for: url, source: SourceRegistry.app[sourceID])
        guard let data = try? await store.data(for: request), !Task.isCancelled,
              let bitmap = Self.decode(data, maxPixelSize: Self.maxPixelSize)
        else { return nil }
        memory[url] = bitmap
        return bitmap
    }

    /// Decodes straight to a thumbnail (JPEG, PNG, WebP, AVIF), never the full image.
    private static func decode(_ data: Data, maxPixelSize: Int) -> CoverBitmap? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return CoverBitmap(image)
    }
}

/// NSCache is thread-safe; this wrapper only states that to the compiler.
private final class MemoryCache: @unchecked Sendable {
    private let cache = NSCache<NSURL, CoverBitmap>()

    init(costLimit: Int) {
        cache.totalCostLimit = costLimit
    }

    subscript(url: URL) -> CoverBitmap? {
        get { cache.object(forKey: url as NSURL) }
        set {
            if let newValue {
                cache.setObject(newValue, forKey: url as NSURL, cost: newValue.cost)
            } else {
                cache.removeObject(forKey: url as NSURL)
            }
        }
    }

    func removeAll() {
        cache.removeAllObjects()
    }
}

/// A cover that fills its frame (the caller sets size and shape). Shows the placeholder
/// while loading, when there is no cover and when the download fails.
struct CoverImage: View {
    let url: URL?
    let sourceID: String
    @State private var bitmap: CoverBitmap?

    init(url: URL?, sourceID: String) {
        self.url = url
        self.sourceID = sourceID
        // Covers already in memory show on the first frame, without a placeholder flash.
        _bitmap = State(initialValue: url.flatMap { CoverPipeline.shared.cached($0) })
    }

    var body: some View {
        Rectangle()
            .fill(YomiTheme.Palette.surface2.color)
            .overlay {
                if let bitmap {
                    Image(decorative: bitmap.image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .scaledToFill()
                } else {
                    Image(YomiIcon.book)
                        .resizable()
                        .frame(width: 24, height: 24)
                        .foregroundStyle(YomiTheme.Palette.text4.color)
                }
            }
            .clipped()
            // Cancelled when the card scrolls away, which also frees its download slot.
            .task(id: url) {
                guard let url else {
                    bitmap = nil
                    return
                }
                if let hit = CoverPipeline.shared.cached(url) {
                    bitmap = hit
                    return
                }
                bitmap = nil
                if let loaded = await CoverPipeline.shared.load(url, sourceID: sourceID) {
                    bitmap = loaded
                }
            }
            .accessibilityHidden(true)
    }
}
