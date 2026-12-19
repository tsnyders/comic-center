import SwiftUI
import YomiCore

/// Left to right and right to left: one page or a spread fitted to the window. A click on the
/// left or right third turns the page; the middle shows or hides the chrome.
struct PagedReader: View {
    let model: ReaderModel
    let close: () -> Void

    var body: some View {
        GeometryReader { proxy in
            spread
                .frame(width: proxy.size.width, height: proxy.size.height)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    clicked(at: tap.location.x / max(proxy.size.width, 1))
                })
        }
        .overlay {
            if model.showsEndPrompt {
                EndOfChapterPrompt(model: model, close: close)
            }
        }
    }

    private var spread: some View {
        let order = model.layout.screenOrder(containing: model.page)
        return HStack(spacing: 0) {
            ForEach(Array(order.enumerated()), id: \.element) { position, index in
                PageCell(model: model, index: index)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment(position, of: order.count))
            }
        }
    }

    /// The two pages of a spread meet in the middle.
    private func alignment(_ position: Int, of count: Int) -> Alignment {
        guard count == 2 else { return .center }
        return position == 0 ? .trailing : .leading
    }

    private func clicked(at fraction: CGFloat) {
        if fraction < 0.3 {
            model.turn(side: .left)
        } else if fraction > 0.7 {
            model.turn(side: .right)
        } else {
            model.toggleChrome()
        }
    }
}

/// Vertical: the chapter as one continuous strip. The first page in view is the current one;
/// the end of the strip offers the next chapter.
struct VerticalReader: View {
    let model: ReaderModel
    let close: () -> Void
    @State private var position = ScrollPosition(idType: Int.self)

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(0..<model.urls.count, id: \.self) { index in
                    PageCell(model: model, index: index)
                        .aspectRatio(model.aspects[index] ?? 0.7, contentMode: .fit)
                        .frame(maxWidth: 960)
                }
                EndOfChapterCard(model: model, close: close)
                    .padding(.vertical, 48)
            }
            .scrollTargetLayout()
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position)
        .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.1) { visible in
            model.visiblePagesChanged(visible)
        }
        .onChange(of: model.jump, initial: true) { _, jump in
            if let jump { position.scrollTo(id: jump.page, anchor: .top) }
        }
        .onTapGesture { model.toggleChrome() }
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
