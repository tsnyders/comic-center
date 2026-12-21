import SwiftUI
import YomiCore

/// A reader window's value: the title and the chapter on screen. A nil chapter opens the
/// title's Continue chapter. The reader writes the chapter back as it moves, so opening the
/// same chapter again brings its window forward.
struct ReaderRoute: Codable, Hashable {
    var mangaID: Int64
    var chapterID: Int64?
}

/// What the Reader menu acts on: the reader in the key window.
struct ReaderActions {
    let hasNext: Bool
    let hasPrevious: Bool
    let next: () -> Void
    let previous: () -> Void
    let zoom: ReaderZoom
    let setZoom: (ReaderZoom) -> Void
}

extension FocusedValues {
    /// Set by a reader window while it is key; nil elsewhere.
    @Entry var readerActions: ReaderActions?
}

/// The Reader menu: chapter navigation with ⌘→ and ⌘←, zoom with ⌘+ ⌘− ⌘0, and the page scale.
struct ReaderCommands: Commands {
    @FocusedValue(\.readerActions) private var actions
    @AppStorage(YomiSettings.pageScaleKey) private var pageScale = YomiSettings.defaultPageScale

    var body: some Commands {
        CommandMenu("Reader") {
            Button("Next Chapter") { actions?.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(actions?.hasNext != true)
            Button("Previous Chapter") { actions?.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(actions?.hasPrevious != true)
            Divider()
            Button("Zoom In") { if let actions { actions.setZoom(actions.zoom.zoomedIn()) } }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(actions?.zoom.canZoomIn != true)
            Button("Zoom Out") { if let actions { actions.setZoom(actions.zoom.zoomedOut()) } }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(actions?.zoom.canZoomOut != true)
            Button("Reset Zoom") { actions?.setZoom(ReaderZoom()) }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(actions?.zoom.isZoomed != true)
            Picker("Page Scale", selection: $pageScale) {
                ForEach(PageScale.allCases, id: \.self) { scale in
                    Text(scale.menuTitle).tag(scale)
                }
            }
        }
    }
}
