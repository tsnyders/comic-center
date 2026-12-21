import Foundation

/// How the reader places a chapter's pages: one page or two-page spreads, which way pages
/// turn, and what the arrows, edge clicks and page label mean. Pages are 0-based.
public struct ReaderLayout: Sendable, Hashable {
    public var pageCount: Int
    public var mode: MangaRecord.ReadingMode
    /// Two pages side by side; paged modes only.
    public var usesSpreads: Bool

    public init(pageCount: Int, mode: MangaRecord.ReadingMode, spread: Bool) {
        self.pageCount = max(pageCount, 0)
        self.mode = mode
        usesSpreads = spread && mode != .vertical
    }

    /// Left to right and right to left turn pages; vertical scrolls.
    public var isPaged: Bool { mode != .vertical }

    private var step: Int { usesSpreads ? 2 : 1 }

    /// The first page of the spread that shows `page`; `page` itself without spreads.
    /// Spreads pair pages 1–2, 3–4, … as printed books do.
    public func spreadStart(_ page: Int) -> Int {
        guard pageCount > 0 else { return 0 }
        let page = min(max(page, 0), pageCount - 1)
        return page - page % step
    }

    /// The pages on screen with `page`, in reading order.
    public func spread(containing page: Int) -> [Int] {
        guard pageCount > 0 else { return [] }
        let start = spreadStart(page)
        return Array(start..<min(start + step, pageCount))
    }

    /// The same pages left to right on screen: right to left puts the first page on the right.
    public func screenOrder(containing page: Int) -> [Int] {
        let pages = spread(containing: page)
        return mode == .rightToLeft ? pages.reversed() : pages
    }

    /// The furthest page on screen with `page`: how far the reader has got.
    public func lastVisible(_ page: Int) -> Int {
        spread(containing: page).last ?? 0
    }

    /// The last page is on screen.
    public func isAtEnd(_ page: Int) -> Bool {
        pageCount > 0 && lastVisible(page) == pageCount - 1
    }

    /// The first page of the next spread; nil on the last one.
    public func next(after page: Int) -> Int? {
        let next = spreadStart(page) + step
        return next < pageCount ? next : nil
    }

    /// The first page of the previous spread; nil on the first one.
    public func previous(before page: Int) -> Int? {
        let start = spreadStart(page)
        return start > 0 ? spreadStart(start - 1) : nil
    }

    public enum Direction: Sendable, Hashable { case forward, backward }
    public enum ScreenSide: Sendable, Hashable { case left, right }

    /// What the left or right arrow key, chevron or page edge does: right to left turns
    /// forward on the left; left to right and vertical turn forward on the right.
    public func direction(_ side: ScreenSide) -> Direction {
        switch (mode, side) {
        case (.rightToLeft, .left), (.leftToRight, .right), (.vertical, .right): .forward
        default: .backward
        }
    }

    /// "7–8 / 20" for a spread, "7 / 20" for one page; 1-based.
    public func label(for page: Int) -> String {
        let pages = spread(containing: page)
        guard let first = pages.first, let last = pages.last else { return "0 / 0" }
        return first == last ? "\(first + 1) / \(pageCount)" : "\(first + 1)–\(last + 1) / \(pageCount)"
    }

    /// The share of the chapter read with `page` on screen, for the progress line.
    public func progress(at page: Int) -> Double {
        pageCount > 0 ? Double(lastVisible(page) + 1) / Double(pageCount) : 0
    }

    /// The pages to keep decoded around `page`, in load order: the pages on screen, then
    /// ahead (prefetch), then a few behind for going back. Everything else is dropped,
    /// so memory stays bounded however long the chapter is.
    public func pagesToKeep(around page: Int, ahead: Int = 4, behind: Int = 2) -> [Int] {
        guard pageCount > 0 else { return [] }
        let shown = spread(containing: page)
        let first = shown.first ?? 0, last = shown.last ?? 0
        let forward = (last + 1)..<min(last + 1 + max(ahead, 0), pageCount)
        let back = stride(from: first - 1, through: max(first - max(behind, 0), 0), by: -1)
        return shown + Array(forward) + Array(back)
    }
}

/// The size to decode a page at, so a huge scan never becomes a huge bitmap.
public enum PageDecodeSize {
    /// The longest side, in pixels, to decode a `width`×`height` page at: scaled down to fit
    /// `maxWidth` across and, for paged reading, `maxHeight` tall, and to at most `maxPixels`
    /// in all; never scaled up. Long strips (no `maxHeight`) keep their full length.
    public static func longestSide(
        width: Int, height: Int, maxWidth: Int, maxHeight: Int?, maxPixels: Int = 12_000_000
    ) -> Int {
        guard width > 0, height > 0 else { return max(width, height, 1) }
        let w = Double(width), h = Double(height)
        var scale = min(1, Double(maxWidth) / w)
        if let maxHeight { scale = min(scale, Double(maxHeight) / h) }
        scale = min(scale, (Double(maxPixels) / (w * h)).squareRoot())
        return max(1, Int((max(w, h) * scale).rounded(.down)))
    }
}

extension TitleDetailPage {
    /// The chapter the reader opens: the one asked for, else the Continue chapter.
    public func readerChapter(id: Int64?) -> ChapterRecord? {
        if let id, let chapter = chapters.first(where: { $0.id == id }) { return chapter }
        return resume?.chapter
    }

    /// The chapter `offset` steps from `chapterID` in reading order (1 is the next one,
    /// -1 the previous), skipping chapters the source no longer lists. Nil past either end.
    public func chapter(_ offset: Int, from chapterID: Int64) -> ChapterRecord? {
        let readable = chapters.filter { !$0.isRemoved || $0.id == chapterID }
        guard let index = readable.firstIndex(where: { $0.id == chapterID }) else { return nil }
        let target = index + offset
        return readable.indices.contains(target) ? readable[target] : nil
    }
}

extension ChapterRecord {
    /// Where the reader opens this chapter: the page reached if it is unfinished,
    /// else the first page.
    public func readerStartPage(pageCount: Int) -> Int {
        guard !isRead, pageCount > 0 else { return 0 }
        return min(max(lastPageRead, 0), pageCount - 1)
    }

    /// "Ch. 142 · Arise", "Ch. 12.5", or the title alone for unnumbered chapters.
    public var readerTitle: String {
        guard let number = numberText else { return title.isEmpty ? "Chapter" : title }
        let label = "Ch. \(number)"
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        // Sources often repeat the number in the title ("Chapter 142"); show it once.
        if trimmed.isEmpty || trimmed.localizedCaseInsensitiveCompare("Chapter \(number)") == .orderedSame {
            return label
        }
        return "\(label) · \(trimmed)"
    }
}
