import Foundation

/// How a page sits in the reader window before zoom, in paged modes (Android's Page Scale).
/// The vertical strip always fits its width.
public enum PageScale: String, CaseIterable, Sendable, Hashable {
    case fitWidth, fitHeight, original

    public var menuTitle: String {
        switch self {
        case .fitWidth: "Fit Width"
        case .fitHeight: "Fit Height"
        case .original: "Original Size"
        }
    }

    /// One page's size in points at zoom 1. `pagesAcross` pages share the width (a spread);
    /// `pixels` is the scan's own size, shown one pixel to a point by Original Size (nil while
    /// it loads: Fit Height stands in). `aspect` is width over height.
    public func pageSize(aspect: CGFloat, pixels: CGSize?, viewport: CGSize, pagesAcross: Int) -> CGSize {
        let aspect = aspect > 0 ? aspect : 0.7
        switch self {
        case .fitWidth:
            let width = viewport.width / CGFloat(max(pagesAcross, 1))
            return CGSize(width: width, height: width / aspect)
        case .fitHeight:
            return CGSize(width: viewport.height * aspect, height: viewport.height)
        case .original:
            guard let pixels, pixels.width > 0, pixels.height > 0 else {
                return PageScale.fitHeight.pageSize(aspect: aspect, pixels: nil, viewport: viewport, pagesAcross: pagesAcross)
            }
            return pixels
        }
    }
}

/// The reader's zoom: 50 % to 400 % of the page scale's size, in Preview-like steps.
public struct ReaderZoom: Sendable, Hashable {
    public static let range: ClosedRange<CGFloat> = 0.5...4
    static let steps: [CGFloat] = [0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4]

    public private(set) var scale: CGFloat

    public init(scale: CGFloat = 1) {
        self.scale = Self.clamped(scale)
    }

    public var isZoomed: Bool { abs(scale - 1) > 0.01 }
    public var canZoomIn: Bool { scale < Self.range.upperBound - 0.001 }
    public var canZoomOut: Bool { scale > Self.range.lowerBound + 0.001 }

    /// ⌘+: the next step up.
    public func zoomedIn() -> ReaderZoom {
        ReaderZoom(scale: Self.steps.first { $0 > scale + 0.001 } ?? Self.range.upperBound)
    }

    /// ⌘−: the next step down.
    public func zoomedOut() -> ReaderZoom {
        ReaderZoom(scale: Self.steps.last { $0 < scale - 0.001 } ?? Self.range.lowerBound)
    }

    /// A double-click: 200 %, or back to 100 % when zoomed (as Android's double-tap).
    public func toggled() -> ReaderZoom {
        ReaderZoom(scale: isZoomed ? 1 : 2)
    }

    /// A pinch: `magnification` times the zoom the pinch started from.
    public func pinched(_ magnification: CGFloat) -> ReaderZoom {
        ReaderZoom(scale: scale * magnification)
    }

    static func clamped(_ scale: CGFloat) -> CGFloat {
        guard scale.isFinite else { return 1 }
        return min(max(scale, range.lowerBound), range.upperBound)
    }

    /// The scroll offset along one axis that keeps the point under `anchor` (a position in the
    /// viewport) in place when the content grows from `content` to `content * factor`. Content
    /// smaller than the viewport is centred, so it has no offset.
    public static func offset(
        keeping anchor: CGFloat, offset: CGFloat, viewport: CGFloat, content: CGFloat, factor: CGFloat
    ) -> CGFloat {
        guard content > 0, viewport > 0, factor > 0 else { return 0 }
        let newContent = content * factor
        let oldInset = max((viewport - content) / 2, 0)
        let newInset = max((viewport - newContent) / 2, 0)
        let fraction = (anchor + offset - oldInset) / content
        let target = fraction * newContent + newInset - anchor
        return min(max(target, 0), max(newContent - viewport, 0))
    }
}

/// Tells a double-click from two clicks in the middle of the page: the second click must come
/// within the system's double-click interval and close to the first. Edge clicks turn pages
/// at once and never pass through here.
public struct DoubleClickDetector: Sendable {
    private var last: (time: Date, point: CGPoint)?
    /// How far apart the two clicks may land, in points.
    static let slop: CGFloat = 6

    public init() {}

    /// Records a click; true when it completes a double-click (which then starts afresh).
    public mutating func click(at point: CGPoint, time: Date, interval: TimeInterval) -> Bool {
        if let last, time.timeIntervalSince(last.time) <= interval,
           abs(point.x - last.point.x) <= Self.slop, abs(point.y - last.point.y) <= Self.slop {
            self.last = nil
            return true
        }
        last = (time, point)
        return false
    }
}
