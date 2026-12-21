import AppKit
import SwiftUI
import YomiCore

/// A reader window's content (GlassMacReader): the route from the window, the database
/// from the app. Always draws the true-black reader surface, whatever the state.
struct ReaderWindow: View {
    @Environment(AppModel.self) private var app
    @Binding var route: ReaderRoute?

    var body: some View {
        ZStack {
            YomiTheme.Palette.readerBlack.color
            if let database = app.database, let start = route {
                ReaderView(database: database, route: start) { route?.chapterID = $0 }
            } else {
                ReaderMessage(
                    icon: .x, title: "Can’t open the reader",
                    message: app.database == nil ? "The library database is not open." : "No chapter was chosen.")
            }
        }
        .ignoresSafeArea()
        .frame(minWidth: 520, minHeight: 420)
        .environment(\.colorScheme, .dark)
    }
}

/// The reader: pages, glass chrome over them, keyboard and pointer handling.
private struct ReaderView: View {
    @State private var model: ReaderModel
    @State private var pointerOnChrome = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    init(database: AppDatabase, route: ReaderRoute, chapterChanged: @escaping (Int64) -> Void) {
        let model = ReaderModel(database: database, route: route)
        model.onChapterChange = chapterChanged
        _model = State(initialValue: model)
    }

    var body: some View {
        ZStack {
            ReaderContent(model: model, close: close)
            ReaderChrome(model: model, close: close)
                .opacity(model.chromeVisible ? 1 : 0)
                .allowsHitTesting(model.chromeVisible)
                .onHover { pointerOnChrome = $0 }
        }
        .animation(.easeInOut(duration: 0.25), value: model.chromeVisible)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: [.down, .repeat], action: handle)
        .onExitCommand(perform: close)
        .onContinuousHover { phase in
            if case .active = phase { model.noteActivity() }
        }
        .navigationTitle(model.heading.isEmpty ? "Reader" : model.heading)
        .focusedSceneValue(\.readerActions, model.actions)
        .task { await model.run() }
        .task { await hideChromeWhenIdle() }
        .onAppear { focused = true }
        .onDisappear { model.close() }
    }

    private func close() {
        dismiss()
    }

    /// Arrows and Space turn pages; ↑ and ↓ too, for the strip. Keys with ⌘, ⌃ or ⌥ go to the menus,
    /// except ⌘=: Zoom In's shortcut is ⌘+, which takes Shift on most layouts.
    private func handle(_ press: KeyPress) -> KeyPress.Result {
        if press.characters == "=", press.modifiers == .command {
            model.setZoom(model.zoom.zoomedIn())
            return .handled
        }
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        switch press.key {
        case .leftArrow: model.turn(side: .left)
        case .rightArrow: model.turn(side: .right)
        case .downArrow: model.turn(.forward)
        case .upArrow: model.turn(.backward)
        case .space: model.turn(press.modifiers.contains(.shift) ? .backward : .forward)
        case .return where model.showsEndPrompt: model.openNeighbour(1)
        case .escape: close()
        default: return .ignored
        }
        return .handled
    }

    /// Checks twice a second; the pointer hides with the chrome until it moves.
    private func hideChromeWhenIdle() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            if model.hideChromeIfIdle(pointerOnChrome: pointerOnChrome) {
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
    }
}

/// The chapter's state: loading, why it failed, or its pages in the title's reading mode.
private struct ReaderContent: View {
    let model: ReaderModel
    let close: () -> Void

    var body: some View {
        switch model.phase {
        case .loading:
            ReaderMessage(icon: nil, title: model.chapter?.readerTitle ?? "Opening…", message: "Loading pages…")
        case .failed(let message, let canRetry):
            ReaderMessage(icon: .x, title: "Couldn’t open this chapter", message: message) {
                if canRetry, let url = model.siteCheckURL {
                    VerifyInBrowserButton(url: { url }) { model.retryChapter() }
                        .buttonStyle(.glassProminent)
                }
                if canRetry {
                    Button("Retry") { model.retryChapter() }
                        .buttonStyle(.glass)
                        .keyboardShortcut(.defaultAction)
                }
                Button("Close Reader", action: close)
                    .buttonStyle(.glass)
            }
        case .ready:
            if model.layout.isPaged {
                PagedReader(model: model, close: close)
            } else {
                VerticalReader(model: model, close: close)
            }
        }
    }
}

/// A centred state on the black surface: an icon or a spinner, a title, one line and actions.
struct ReaderMessage<Actions: View>: View {
    let icon: YomiIcon?
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 12) {
            if let icon {
                Image(icon)
                    .resizable()
                    .frame(width: 40, height: 40)
                    .foregroundStyle(YomiTheme.Palette.signal.color)
            } else {
                ProgressView()
                    .controlSize(.large)
            }
            Text(title)
                .yomiText(YomiTheme.title)
                .foregroundStyle(.white)
            Text(message)
                .yomiText(YomiTheme.bodyS)
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .textSelection(.enabled)
            HStack(spacing: 10) { actions }
                .padding(.top, 6)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension ReaderMessage where Actions == EmptyView {
    init(icon: YomiIcon?, title: String, message: String) {
        self.init(icon: icon, title: title, message: message) { EmptyView() }
    }
}
