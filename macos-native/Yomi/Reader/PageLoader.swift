import Foundation
import ImageIO
import YomiCore

/// A decoded page. CGImage is immutable, so sharing it across threads is safe.
final class PageBitmap: @unchecked Sendable {
    let image: CGImage
    /// The page's size before decoding downsampled it, for Original Size.
    let pixels: CGSize

    init(_ image: CGImage, pixels: CGSize) {
        self.image = image
        self.pixels = pixels
    }

    /// Width over height.
    var aspect: CGFloat { CGFloat(image.width) / CGFloat(max(image.height, 1)) }
}

/// The page data could not be read as an image.
struct PageDecodeError: LocalizedError {
    var errorDescription: String? { "This page isn’t an image the Mac can show." }
}

/// Reads downloaded pages from disk (file URLs), or downloads them, and decodes them. Downloads go through a small URL cache
/// (Caches/Yomi/pages), at most four at a time, with the source's image headers and the
/// Cloudflare cookie for hosts that passed a site check. Pages
/// decode off the main actor straight to screen size, so a 4000 px scan never sits in
/// memory at full size; the reader keeps only the pages around the one on screen.
enum PageLoader {
    /// How large a page may decode.
    enum Box {
        /// A page fitted into the window: about 1800×2600 px, a full-height page on a 5K display.
        case page
        /// A strip page: fitted to the strip's width, any height up to the pixel cap.
        case strip
    }

    /// Downloaded pages, capped at 256 MB on disk (URLCache trims it); Settings shows and clears it.
    static let cache: URLCache = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return URLCache(
            memoryCapacity: 16 * 1024 * 1024, diskCapacity: 256 * 1024 * 1024,
            directory: caches.appending(path: "Yomi/pages", directoryHint: .isDirectory))
    }()

    private static let downloader: PageDownloader = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = cache
        let session = URLSession(configuration: configuration)
        return PageDownloader(maxConcurrentDownloads: 4) { request in
            let clearance = await OnlineSources.clearance
            return try await CoverStore.fetch(with: session, clearance: clearance)(request)
        }
    }()

    @concurrent
    static func load(_ url: URL, source: (any MangaSource)?, box: Box) async throws -> PageBitmap {
        let data = url.isFileURL ? try Data(contentsOf: url) : try await downloader.data(for: url, source: source)
        try Task.checkCancellation()
        return try decode(data, box: box)
    }

    private static func decode(_ data: Data, box: Box) throws -> PageBitmap {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw PageDecodeError() }
        let longest = switch box {
        case .page: PageDecodeSize.longestSide(width: width, height: height, maxWidth: 1800, maxHeight: 2600)
        case .strip: PageDecodeSize.longestSide(width: width, height: height, maxWidth: 1600, maxHeight: nil, maxPixels: 8_000_000)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longest,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw PageDecodeError()
        }
        return PageBitmap(image, pixels: CGSize(width: width, height: height))
    }
}
