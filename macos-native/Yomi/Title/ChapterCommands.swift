import SwiftUI

/// What the Chapter menu acts on: the chapters selected on the title screen.
struct ChapterActions {
    let count: Int
    let open: () -> Void
    let setRead: (Bool) -> Void
    let markPreviousRead: () -> Void
}

extension FocusedValues {
    /// Set by the title screen while it is in the key window; nil elsewhere.
    @Entry var chapterActions: ChapterActions?
}

/// The Chapter menu: the list's context-menu actions with keyboard shortcuts.
/// Return or a double-click also opens the selected chapter.
struct ChapterCommands: Commands {
    @FocusedValue(\.chapterActions) private var actions

    private var count: Int { actions?.count ?? 0 }

    var body: some Commands {
        CommandMenu("Chapter") {
            Button("Open") { actions?.open() }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(count != 1)
            Divider()
            Button("Mark as Read") { actions?.setRead(true) }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled(count == 0)
            Button("Mark as Unread") { actions?.setRead(false) }
                .keyboardShortcut("u", modifiers: [.command, .shift, .option])
                .disabled(count == 0)
            Button("Mark Previous as Read") { actions?.markPreviousRead() }
                .keyboardShortcut("u", modifiers: [.command, .option])
                .disabled(count != 1)
        }
    }
}
