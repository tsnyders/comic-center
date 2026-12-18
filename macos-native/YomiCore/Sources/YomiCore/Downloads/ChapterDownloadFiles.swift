import Foundation

/// Downloaded chapters on disk: `<root>/<source>/<title>/<chapter>/0001.jpg …` plus a
/// `manifest.json`, written last, once every page is there. In the app the root is
/// Application Support/Yomi/Downloads.
public struct ChapterDownloadFiles: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    static let manifestName = "manifest.json"
    static let extensions: Set<String> = ["jpg", "png", "gif", "webp", "avif"]

    public func directory(manga: MangaRecord, chapter: ChapterRecord) -> URL {
        root.appendingPathComponent(Self.safeName(manga.sourceID), isDirectory: true)
            .appendingPathComponent(Self.safeName(manga.sourceMangaID), isDirectory: true)
            .appendingPathComponent(Self.safeName(chapter.sourceChapterID), isDirectory: true)
    }

    /// A folder name for a source id. Plain lowercase ids are kept as they are; anything else
    /// (slashes, JSON, capitals, which collide on a case-insensitive disk) becomes a readable
    /// prefix plus a hash of the whole id.
    static func safeName(_ id: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._-")
        if !id.isEmpty, id.count <= 64, !id.hasPrefix("."), id.allSatisfy(allowed.contains) { return id }
        let readable = String(id.lowercased().map { allowed.contains($0) ? $0 : "_" }.drop { $0 == "." }.prefix(40))
        return (readable.isEmpty ? "id" : readable) + "-" + Covers.fnv1aHex(id)
    }

    /// "0001.jpg" for the first page.
    static func pageName(_ index: Int, ext: String) -> String {
        let number = String(index + 1)
        return String(repeating: "0", count: max(0, 4 - number.count)) + number + "." + ext
    }

    /// The file extension for page bytes: from the magic bytes, else the Content-Type.
    /// Nil when neither says image (a challenge or error page served with 200).
    static func pageExtension(data: Data, contentType: String?) -> String? {
        let head = [UInt8](data.prefix(12))
        func bytes(_ range: Range<Int>, _ text: String) -> Bool {
            head.count >= range.upperBound && Array(head[range]) == Array(text.utf8)
        }
        if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if bytes(0..<4, "GIF8") { return "gif" }
        if bytes(0..<4, "RIFF"), bytes(8..<12, "WEBP") { return "webp" }
        if bytes(4..<12, "ftypavif") || bytes(4..<12, "ftypavis") { return "avif" }
        let mime = contentType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
        return switch mime {
        case "image/jpeg", "image/jpg": "jpg"
        case "image/png": "png"
        case "image/gif": "gif"
        case "image/webp": "webp"
        case "image/avif": "avif"
        default: nil
        }
    }

    /// Finished page files in `folder` by page index. Temporary files from atomic writes
    /// and anything else are ignored.
    func storedPages(in folder: URL) -> [Int: (name: String, bytes: Int64)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var pages: [Int: (name: String, bytes: Int64)] = [:]
        for name in names {
            let parts = name.split(separator: ".")
            guard parts.count == 2, parts[0].count == 4, let number = Int(parts[0]), number > 0,
                  Self.extensions.contains(String(parts[1])),
                  let size = Self.fileSize(folder.appendingPathComponent(name)), size > 0
            else { continue }
            pages[number - 1] = (name, size)
        }
        return pages
    }

    static func fileSize(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    // MARK: Manifest

    /// Written last: its presence means every listed page was on disk.
    struct Manifest: Codable, Equatable {
        var sourceID: String
        var mangaID: String
        var chapterID: String
        var title: String
        var chapter: String
        /// Page file names in reading order.
        var pages: [String]
        var bytes: Int64
        var completedAt: Date
    }

    func writeManifest(_ manifest: Manifest, in folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: folder.appendingPathComponent(Self.manifestName), options: .atomic)
    }

    func manifest(in folder: URL) -> Manifest? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.manifestName)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Manifest.self, from: data)
    }

    // MARK: Reader

    /// The downloaded pages as file URLs, in order; nil unless the chapter finished
    /// downloading and every page file is still on disk.
    public func localPages(manga: MangaRecord, chapter: ChapterRecord) -> [URL]? {
        let folder = directory(manga: manga, chapter: chapter)
        guard let manifest = manifest(in: folder), !manifest.pages.isEmpty,
              manifest.sourceID == manga.sourceID, manifest.mangaID == manga.sourceMangaID,
              manifest.chapterID == chapter.sourceChapterID
        else { return nil }
        let urls = manifest.pages.map { folder.appendingPathComponent($0) }
        guard urls.allSatisfy({ (Self.fileSize($0) ?? 0) > 0 }) else { return nil }
        return urls
    }

    /// The reader's page list: the downloaded files when they are all there (no network,
    /// no page-list request), else `remote()`, the source's page URLs.
    @concurrent
    public func readerPages(
        manga: MangaRecord, chapter: ChapterRecord, remote: @Sendable () async throws -> [URL]
    ) async throws -> [URL] {
        if let local = localPages(manga: manga, chapter: chapter) { return local }
        return try await remote()
    }

    // MARK: Space

    /// Bytes used by every downloaded file.
    public func spaceUsed() -> Int64 {
        guard let files = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true
            else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}
