import AppKit
import SwiftUI
import YomiCore

/// The reader's floating chrome (GlassMacReader): a teal progress line along the top edge,
/// the title pill and the page bar, both dark glass over the pages.
struct ReaderChrome: View {
    let model: ReaderModel
    let close: () -> Void

    var body: some View {
        GlassEffectContainer {
            VStack(spacing: 0) {
                ReaderProgressLine(progress: model.progress)
                ReaderTitleBar(model: model, close: close)
                    .padding(.top, 10)
                Spacer(minLength: 0)
                if model.phase == .ready {
                    ReaderPageBar(model: model)
                        .padding(.bottom, 18)
                }
            }
        }
    }
}

private extension Glass {
    /// The design's dark glass: regular glass tinted toward black, legible over any page.
    static var readerDark: Glass { .regular.tint(.black.opacity(0.4)) }
}

private struct ReaderProgressLine: View {
    let progress: Double

    var body: some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(YomiTheme.Palette.signal.color)
                .frame(width: proxy.size.width * min(max(progress, 0), 1))
        }
        .frame(height: 2)
        .accessibilityHidden(true)
    }
}

/// The centred pill: chapter list, "Title · Ch. 142 · Arise", reading direction and more.
private struct ReaderTitleBar: View {
    let model: ReaderModel
    let close: () -> Void
    @State private var showsChapters = false

    var body: some View {
        HStack(spacing: 14) {
            Button { showsChapters.toggle() } label: {
                ReaderIcon(icon: .sidebar)
            }
            .help("Chapters")
            .popover(isPresented: $showsChapters, arrowEdge: .bottom) {
                ReaderChapterList(model: model) { showsChapters = false }
            }
            Text(model.heading)
                .yomiText(YomiTheme.label)
                .foregroundStyle(.white)
                .lineLimit(1)
                .frame(maxWidth: 420)
            ReaderDirectionMenu(model: model)
            ReaderMoreMenu(model: model, close: close)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect(.readerDark, in: Capsule())
    }
}

/// Reading Direction, written back to the title.
private struct ReaderDirectionMenu: View {
    let model: ReaderModel

    private var mode: Binding<MangaRecord.ReadingMode> {
        Binding(get: { model.mode }, set: { model.setReadingMode($0) })
    }

    var body: some View {
        Menu {
            Picker("Reading Direction", selection: mode) {
                ForEach(MangaRecord.ReadingMode.allCases, id: \.self) { mode in
                    Text(mode.menuTitle).tag(mode)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "arrow.left.arrow.right")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Reading Direction")
        .disabled(model.title == nil)
    }
}

private struct ReaderMoreMenu: View {
    let model: ReaderModel
    let close: () -> Void
    @AppStorage(YomiSettings.pageScaleKey) private var pageScale = YomiSettings.defaultPageScale

    var body: some View {
        Menu {
            Button("Previous Chapter") { model.openNeighbour(-1) }
                .disabled(model.previousChapter == nil)
            Button("Next Chapter") { model.openNeighbour(1) }
                .disabled(model.nextChapter == nil)
            Divider()
            Button("Zoom In") { model.setZoom(model.zoom.zoomedIn()) }
                .disabled(!model.zoom.canZoomIn)
            Button("Zoom Out") { model.setZoom(model.zoom.zoomedOut()) }
                .disabled(!model.zoom.canZoomOut)
            Button("Reset Zoom") { model.setZoom(ReaderZoom()) }
                .disabled(!model.zoom.isZoomed)
            if model.layout.isPaged {
                Picker("Page Scale", selection: $pageScale) {
                    ForEach(PageScale.allCases, id: \.self) { scale in
                        Text(scale.menuTitle).tag(scale)
                    }
                }
                Toggle("Two-Page Spread", isOn: Binding(get: { model.usesSpreads }, set: { model.usesSpreads = $0 }))
            }
            Divider()
            Button("Toggle Full Screen") { NSApp.keyWindow?.toggleFullScreen(nil) }
            Divider()
            Button("Close Reader", action: close)
        } label: {
            ReaderIcon(icon: .dots)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
    }
}

/// Every chapter the source lists; the open one is marked, read ones dimmed.
private struct ReaderChapterList: View {
    let model: ReaderModel
    let done: () -> Void

    var body: some View {
        ScrollViewReader { proxy in
            List(model.chapterChoices, id: \.id) { chapter in
                Button {
                    model.open(chapter)
                    done()
                } label: {
                    HStack {
                        Text(chapter.readerTitle)
                            .lineLimit(1)
                            .foregroundStyle(chapter.isRead ? .secondary : .primary)
                        Spacer()
                        if chapter.id == model.chapter?.id {
                            Image(systemName: "checkmark")
                                .foregroundStyle(YomiTheme.Palette.signal.color)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .onAppear { proxy.scrollTo(model.chapter?.id, anchor: .center) }
        }
        .frame(width: 320, height: 420)
    }
}

/// The page bar: previous and next chapter, the page slider, "7–8 / 20" and Single/Spread.
/// Right to left flips the slider and swaps the chevrons: the left chevron then opens the
/// next chapter, matching the way the pages turn.
private struct ReaderPageBar: View {
    let model: ReaderModel

    private var rightToLeft: Bool { model.mode == .rightToLeft }

    var body: some View {
        HStack(spacing: 12) {
            chevron(.chevronLeft, offset: rightToLeft ? 1 : -1)
            ReaderPageSlider(model: model)
                .environment(\.layoutDirection, rightToLeft ? .rightToLeft : .leftToRight)
            Text(model.layout.label(for: model.page))
                .yomiText(YomiTheme.meta)
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize()
            if model.layout.isPaged {
                Picker("Pages", selection: Binding(get: { model.usesSpreads }, set: { model.usesSpreads = $0 })) {
                    Text("Single").tag(false)
                    Text("Spread").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            chevron(.chevronRight, offset: rightToLeft ? -1 : 1)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: 560)
        .glassEffect(.readerDark, in: RoundedRectangle(cornerRadius: YomiTheme.Radius.lg, style: .continuous))
    }

    private func chevron(_ icon: YomiIcon, offset: Int) -> some View {
        let target = offset > 0 ? model.nextChapter : model.previousChapter
        let help: String = offset > 0 ? "Next Chapter (⌘→)" : "Previous Chapter (⌘←)"
        return Button { model.openNeighbour(offset) } label: {
            ReaderIcon(icon: icon)
                .foregroundStyle(.white.opacity(target == nil ? 0.3 : 0.85))
        }
        .disabled(target == nil)
        .help(help)
    }
}

private struct ReaderPageSlider: View {
    let model: ReaderModel

    private var value: Binding<Double> {
        Binding(get: { Double(model.page) }, set: { model.go(to: Int($0.rounded())) })
    }

    var body: some View {
        Slider(value: value, in: 0...Double(max(model.urls.count - 1, 1)))
            .controlSize(.small)
            .tint(YomiTheme.Palette.signal.color)
            .disabled(model.urls.count < 2)
            .accessibilityLabel("Page")
    }
}

/// A Yomi icon at the chrome's 18 pt.
private struct ReaderIcon: View {
    let icon: YomiIcon

    var body: some View {
        Image(icon)
            .resizable()
            .frame(width: 18, height: 18)
    }
}
