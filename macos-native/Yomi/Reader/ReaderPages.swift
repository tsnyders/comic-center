import AppKit
import SwiftUI
import YomiCore

/// Left to right and right to left: one page or a spread at the Page Scale setting, times the
/// window's zoom. A click on the left or right third turns the page; the middle shows or hides
/// the chrome, and a double-click there zooms.
struct PagedReader: View {
    let model: ReaderModel
    let close: () -> Void
    @AppStorage(YomiSettings.pageScaleKey) private var pageScale = YomiSettings.defaultPageScale
    @State private var position = ScrollPosition()

    var body: some View {
        GeometryReader { proxy in
            let viewport = proxy.size
            ScrollView([.horizontal, .vertical]) {
                spread(in: viewport)
                    .frame(minWidth: viewport.width, minHeight: viewport.height)
                    .contentShape(Rectangle())
            }
            .scrollBounceBehavior(.basedOnSize, axes: [.horizontal, .vertical])
            .scrollPosition($position)
            .modifier(ReaderZooming(
                model: model, position: $position, viewport: viewport, paged: true,
                pagesSize: { scale in pagesSize(in: viewport, zoom: scale) },
                start: { start(in: viewport) },
                startTrigger: [model.page, PageScale.allCases.firstIndex(of: pageScale) ?? 0]))
        }
        .overlay {
            if model.showsEndPrompt {
                EndOfChapterPrompt(model: model, close: close)
            }
        }
    }

    private func spread(in viewport: CGSize) -> some View {
        let order = model.layout.screenOrder(containing: model.page)
        return HStack(spacing: 0) {
            ForEach(order, id: \.self) { index in
                let size = pageSize(index, in: viewport, across: order.count)
                PageCell(model: model, index: index)
                    .frame(width: size.width * model.zoom.scale, height: size.height * model.zoom.scale)
            }
        }
    }

    private func pageSize(_ index: Int, in viewport: CGSize, across: Int) -> CGSize {
        pageScale.pageSize(aspect: model.aspects[index] ?? 0.7, pixels: model.pixels[index], viewport: viewport, pagesAcross: across)
    }

    /// The spread's size at a zoom: the pages side by side, as tall as the tallest.
    private func pagesSize(in viewport: CGSize, zoom: CGFloat) -> CGSize {
        let order = model.layout.screenOrder(containing: model.page)
        let sizes: [CGSize] = order.map { (index: Int) -> CGSize in pageSize(index, in: viewport, across: order.count) }
        let width: CGFloat = sizes.reduce(0) { (total: CGFloat, size: CGSize) -> CGFloat in total + size.width }
        let height: CGFloat = sizes.map { (size: CGSize) -> CGFloat in size.height }.max() ?? 0
        return CGSize(width: width * zoom, height: height * zoom)
    }

    /// A new page starts at its top, on the side reading starts from.
    private func start(in viewport: CGSize) -> CGPoint {
        let pages = pagesSize(in: viewport, zoom: model.zoom.scale)
        return CGPoint(x: model.mode == .rightToLeft ? max(pages.width - viewport.width, 0) : 0, y: 0)
    }
}

/// Vertical: the chapter as one continuous strip, fitted to the window's width (at most 960 pt)
/// times the zoom. The first page in view is the current one; the end of the strip offers the
/// next chapter.
struct VerticalReader: View {
    let model: ReaderModel
    let close: () -> Void
    @State private var position = ScrollPosition(idType: Int.self)

    var body: some View {
        GeometryReader { proxy in
            let viewport = proxy.size
            let width = min(viewport.width, 960) * model.zoom.scale
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(spacing: 0) {
                    ForEach(0..<model.urls.count, id: \.self) { index in
                        PageCell(model: model, index: index)
                            .frame(width: width, height: width / (model.aspects[index] ?? 0.7))
                    }
                    EndOfChapterCard(model: model, close: close)
                        .padding(.vertical, 48)
                }
                .scrollTargetLayout()
                .frame(minWidth: viewport.width)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .scrollPosition($position)
            .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.1) { visible in
                model.visiblePagesChanged(visible)
            }
            .onChange(of: model.jump, initial: true) { _, jump in
                if let jump { position.scrollTo(id: jump.page, anchor: .top) }
            }
            .modifier(ReaderZooming(
                model: model, position: $position, viewport: viewport, paged: false,
                pagesSize: { scale in stripSize(in: viewport, zoom: scale) }))
        }
    }

    private func stripSize(in viewport: CGSize, zoom: CGFloat) -> CGSize {
        let width = min(viewport.width, 960) * zoom
        let height: CGFloat = model.urls.indices.reduce(0) { (total: CGFloat, index: Int) -> CGFloat in
            total + width / (model.aspects[index] ?? 0.7)
        }
        return CGSize(width: width, height: height)
    }
}

/// Zoom for both readers: pinch on the trackpad, a double-click in the middle, or the menu and
/// keys. The point under the pointer (the window's centre for the menu) stays where it is.
/// A single click in the middle shows or hides the chrome once it can't be a double-click.
private struct ReaderZooming: ViewModifier {
    let model: ReaderModel
    @Binding var position: ScrollPosition
    let viewport: CGSize
    /// Paged: the left and right thirds turn the page at once, and the size is exact. The strip's
    /// height is an estimate, so only its width tells when the zoomed layout is in place.
    let paged: Bool
    /// The pages' size at a zoom scale, before centring in the window.
    let pagesSize: (CGFloat) -> CGSize
    /// Where a new page starts, scrolled to whenever `startTrigger` changes.
    var start: (() -> CGPoint)?
    var startTrigger: [Int] = []

    @State private var offset = CGPoint.zero
    @State private var contentSize = CGSize.zero
    /// Where to scroll once the layout reaches the size it is for.
    @State private var pending: (point: CGPoint, size: CGSize)?
    @State private var pinchStart: ReaderZoom?
    @State private var clicks = DoubleClickDetector()
    @State private var chromeToggle: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGPoint.self, of: { (geometry: ScrollGeometry) -> CGPoint in geometry.contentOffset }) { _, new in
                offset = new
            }
            .onScrollGeometryChange(for: CGSize.self, of: { (geometry: ScrollGeometry) -> CGSize in geometry.contentSize }) { _, new in
                contentSize = new
                if let pending, fits(pending.size) {
                    self.pending = nil
                    position.scrollTo(point: pending.point)
                }
            }
            .onChange(of: model.zoom) { old, new in rescroll(from: old.scale, to: new.scale) }
            .onChange(of: startTrigger, initial: true) {
                if let start { scroll(to: start(), at: model.zoom.scale) }
            }
            .simultaneousGesture(MagnifyGesture()
                .onChanged { value in
                    let start = pinchStart ?? model.zoom
                    pinchStart = start
                    model.setZoom(start.pinched(value.magnification), at: value.startLocation)
                }
                .onEnded { _ in pinchStart = nil })
            .gesture(SpatialTapGesture().onEnded { tap in clicked(at: tap.location) })
    }

    private func clicked(at point: CGPoint) {
        let fraction = point.x / max(viewport.width, 1)
        if paged, fraction < 0.3 {
            model.turn(side: .left)
        } else if paged, fraction > 0.7 {
            model.turn(side: .right)
        } else {
            chromeToggle?.cancel()
            let interval = NSEvent.doubleClickInterval
            if clicks.click(at: point, time: Date(), interval: interval) {
                model.setZoom(model.zoom.toggled(), at: point)
            } else {
                chromeToggle = Task {
                    try? await Task.sleep(for: .seconds(interval))
                    guard !Task.isCancelled else { return }
                    model.toggleChrome()
                }
            }
        }
    }

    /// Scrolls so the zoom's anchor shows the same spot of the page as before.
    private func rescroll(from old: CGFloat, to new: CGFloat) {
        guard old > 0, viewport.width > 0, viewport.height > 0 else { return }
        let factor = new / old
        let anchor = model.zoomAnchor ?? CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let before = pagesSize(old)
        // Mid-pinch the last step may not have scrolled yet: build on where it was headed.
        let current = pending?.point ?? offset
        let target = CGPoint(
            x: ReaderZoom.offset(keeping: anchor.x, offset: current.x, viewport: viewport.width, content: before.width, factor: factor),
            y: ReaderZoom.offset(keeping: anchor.y, offset: current.y, viewport: viewport.height, content: before.height, factor: factor))
        scroll(to: target, at: new)
    }

    /// Scrolls now if the layout already has the size for `scale`, or once it does; scrolling
    /// earlier would stop at the old size's edge.
    private func scroll(to point: CGPoint, at scale: CGFloat) {
        let pages = pagesSize(scale)
        let size = CGSize(width: max(pages.width, viewport.width), height: max(pages.height, viewport.height))
        if fits(size) {
            pending = nil
            position.scrollTo(point: point)
        } else {
            pending = (point, size)
        }
    }

    private func fits(_ size: CGSize) -> Bool {
        abs(contentSize.width - size.width) < 1 && (!paged || abs(contentSize.height - size.height) < 1)
    }
}

/// One page: the image, a spinner while it loads, or why it failed with Retry.
private struct PageCell: View {
    let model: ReaderModel
    let index: Int

    var body: some View {
        switch model.pages[index] {
        case .loaded(let bitmap):
            Image(decorative: bitmap.image, scale: 1)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .accessibilityLabel("Page \(index + 1)")
        case .failed(let message):
            PageProblem(index: index, message: message, url: model.urls[index], retrySiteCheck: { model.retrySiteCheckPages() }) {
                model.retryPage(index)
            }
        case .loading, nil:
            VStack(spacing: 10) {
                ProgressView()
                Text("Page \(index + 1)")
                    .yomiText(YomiTheme.meta)
                    .foregroundStyle(.white.opacity(0.45))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(minHeight: 240)
        }
    }
}

private struct PageProblem: View {
    let index: Int
    let message: String
    let url: URL
    let retrySiteCheck: () -> Void
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text("Page \(index + 1) didn’t load")
                .yomiText(YomiTheme.labelXl)
                .foregroundStyle(.white)
            Text(message)
                .yomiText(YomiTheme.bodyS)
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            if message == SiteCheckRequired.message {
                VerifyInBrowserButton(url: { url }, retry: retrySiteCheck)
                    .buttonStyle(.glassProminent)
            }
            Button("Retry", action: retry)
                .buttonStyle(.glass)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .frame(minHeight: 240)
    }
}

/// Past the last page in paged modes: go on to the next chapter, or close at the latest one.
/// Turning back dismisses it.
private struct EndOfChapterPrompt: View {
    let model: ReaderModel
    let close: () -> Void

    var body: some View {
        EndOfChapterCard(model: model, close: close)
            .padding(28)
            .glassEffect(
                .regular.tint(.black.opacity(0.45)),
                in: RoundedRectangle(cornerRadius: YomiTheme.Radius.lg, style: .continuous))
            .transition(.opacity)
    }
}

private struct EndOfChapterCard: View {
    let model: ReaderModel
    let close: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text("End of \(model.chapter?.readerTitle ?? "chapter")")
                .yomiText(YomiTheme.meta)
                .foregroundStyle(YomiTheme.Palette.signal.color)
            if let next = model.nextChapter {
                Text("Next: \(next.readerTitle)")
                    .yomiText(YomiTheme.title)
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                HStack(spacing: 10) {
                    Button("Read Next Chapter") { model.open(next) }
                        .buttonStyle(.glassProminent)
                        .tint(YomiTheme.Palette.signal.color)
                    Button("Close Reader", action: close)
                        .buttonStyle(.glass)
                }
                .padding(.top, 6)
            } else {
                Text("You’re up to date")
                    .yomiText(YomiTheme.title)
                    .foregroundStyle(.white)
                Button("Close Reader", action: close)
                    .buttonStyle(.glass)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: 360)
    }
}
