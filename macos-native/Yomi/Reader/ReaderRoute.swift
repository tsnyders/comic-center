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
}

extension FocusedValues {
    /// Set by a reader window while it is key; nil elsewhere.
    @Entry var readerActions: ReaderActions?
}

/// The Reader menu: chapter navigation with ⌘→ and ⌘←.
struct ReaderCommands: Commands {
    @FocusedValue(\.readerActions) private var actions

    var body: some Commands {
        CommandMenu("Reader") {
            Button("Next Chapter") { actions?.next() }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(actions?.hasNext != true)
            Button("Previous Chapter") { actions?.previous() }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(actions?.hasPrevious != true)
        }
    }
}
