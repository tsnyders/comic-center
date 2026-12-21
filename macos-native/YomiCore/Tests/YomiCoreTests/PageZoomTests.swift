import Foundation
import Testing
@testable import YomiCore

// MARK: Page scale

@Test func fitWidthSharesTheWidthInASpread() {
    let viewport = CGSize(width: 1200, height: 800)
    let single: CGSize = PageScale.fitWidth.pageSize(aspect: 0.5, pixels: nil, viewport: viewport, pagesAcross: 1)
    #expect(single == CGSize(width: 1200, height: 2400))
    let spread: CGSize = PageScale.fitWidth.pageSize(aspect: 0.5, pixels: nil, viewport: viewport, pagesAcross: 2)
    #expect(spread == CGSize(width: 600, height: 1200))
}

@Test func fitHeightFillsTheHeight() {
    let viewport = CGSize(width: 1200, height: 800)
    let size: CGSize = PageScale.fitHeight.pageSize(aspect: 0.5, pixels: nil, viewport: viewport, pagesAcross: 2)
    #expect(size == CGSize(width: 400, height: 800))
}

@Test func originalShowsOnePixelToAPointAndFitsHeightWhileLoading() {
    let viewport = CGSize(width: 1200, height: 800)
    let pixels = CGSize(width: 960, height: 1400)
    let loaded: CGSize = PageScale.original.pageSize(aspect: 0.7, pixels: pixels, viewport: viewport, pagesAcross: 1)
    #expect(loaded == pixels)
    let loading: CGSize = PageScale.original.pageSize(aspect: 0.5, pixels: nil, viewport: viewport, pagesAcross: 1)
    #expect(loading == CGSize(width: 400, height: 800))
}

@Test func unknownAspectFallsBackToAPortraitPage() {
    let size: CGSize = PageScale.fitHeight.pageSize(aspect: 0, pixels: nil, viewport: CGSize(width: 100, height: 100), pagesAcross: 1)
    #expect(abs(size.width - 70) < 0.001)
}

@Test func pageScaleNamesAreStable() {
    let raw: [String] = PageScale.allCases.map { (scale: PageScale) -> String in scale.rawValue }
    #expect(raw == ["fitWidth", "fitHeight", "original"])
}

// MARK: Zoom

@Test func zoomStepsUpAndDownAndStopsAtTheEnds() {
    var zoom = ReaderZoom()
    #expect(!zoom.isZoomed)
    zoom = zoom.zoomedIn()
    #expect(zoom.scale == 1.25)
    zoom = zoom.zoomedIn().zoomedIn().zoomedIn().zoomedIn().zoomedIn().zoomedIn()
    #expect(zoom.scale == 4)
    #expect(!zoom.canZoomIn)
    #expect(zoom.zoomedIn().scale == 4)
    zoom = ReaderZoom().zoomedOut()
    #expect(zoom.scale == 0.75)
    zoom = zoom.zoomedOut().zoomedOut()
    #expect(zoom.scale == 0.5)
    #expect(!zoom.canZoomOut)
}

@Test func zoomStepsFromBetweenSteps() {
    let zoom = ReaderZoom(scale: 1.6)
    #expect(zoom.zoomedIn().scale == 2)
    #expect(zoom.zoomedOut().scale == 1.5)
}

@Test func doubleClickTogglesBetween100And200() {
    #expect(ReaderZoom().toggled().scale == 2)
    #expect(ReaderZoom(scale: 3).toggled().scale == 1)
    #expect(ReaderZoom(scale: 0.5).toggled().scale == 1)
}

@Test func pinchMultipliesAndClamps() {
    #expect(ReaderZoom(scale: 2).pinched(1.5).scale == 3)
    #expect(ReaderZoom(scale: 2).pinched(10).scale == 4)
    #expect(ReaderZoom(scale: 1).pinched(0.1).scale == 0.5)
    #expect(ReaderZoom(scale: .nan).scale == 1)
}

@Test func zoomKeepsThePointUnderTheAnchor() {
    // 1000 pt of content in a 500 pt viewport, scrolled 200: the anchor at 100 shows content 300.
    let offset: CGFloat = ReaderZoom.offset(keeping: 100, offset: 200, viewport: 500, content: 1000, factor: 2)
    #expect(offset == 500) // content 600 of 2000 is now under 100
    // Zooming out past the viewport centres the content: no offset.
    #expect(ReaderZoom.offset(keeping: 250, offset: 200, viewport: 500, content: 1000, factor: 0.25) == 0)
}

@Test func zoomFromCentredContentKeepsTheAnchor() {
    // 400 pt centred in 500 (inset 50). The anchor at 250 is the content's middle (200).
    let offset: CGFloat = ReaderZoom.offset(keeping: 250, offset: 0, viewport: 500, content: 400, factor: 2)
    #expect(offset == 150) // middle of 800 is 400; 400 - 250
}

@Test func zoomOffsetStaysInsideTheContent() {
    // Scrolled to the end and zooming out a little: 401 would run past the end of 900 pt.
    let offset: CGFloat = ReaderZoom.offset(keeping: 490, offset: 500, viewport: 500, content: 1000, factor: 0.9)
    #expect(abs(offset - 400) < 0.001)
    #expect(ReaderZoom.offset(keeping: 0, offset: 0, viewport: 0, content: 1000, factor: 2) == 0)
}

// MARK: Clicks

@Test func twoQuickNearbyClicksAreADoubleClick() {
    var clicks = DoubleClickDetector()
    let start = Date(timeIntervalSince1970: 1000)
    let first: Bool = clicks.click(at: CGPoint(x: 100, y: 100), time: start, interval: 0.4)
    let second: Bool = clicks.click(at: CGPoint(x: 103, y: 98), time: start.addingTimeInterval(0.2), interval: 0.4)
    // A third click starts a new pair.
    let third: Bool = clicks.click(at: CGPoint(x: 103, y: 98), time: start.addingTimeInterval(0.3), interval: 0.4)
    #expect([first, second, third] == [false, true, false])
}

@Test func slowOrDistantClicksAreSingle() {
    var clicks = DoubleClickDetector()
    let start = Date(timeIntervalSince1970: 1000)
    let first: Bool = clicks.click(at: CGPoint(x: 100, y: 100), time: start, interval: 0.4)
    let slow: Bool = clicks.click(at: CGPoint(x: 100, y: 100), time: start.addingTimeInterval(0.5), interval: 0.4)
    let distant: Bool = clicks.click(at: CGPoint(x: 140, y: 100), time: start.addingTimeInterval(0.6), interval: 0.4)
    #expect([first, slow, distant] == [false, false, false])
}
