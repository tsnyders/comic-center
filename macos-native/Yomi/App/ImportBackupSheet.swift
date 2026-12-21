import SwiftUI
import YomiCore

/// The sheet for an Android backup import: passphrase (locked backups only), progress, then
/// the summary or the importer's error. Its content follows `AppModel.importFlow.phase`.
struct ImportBackupSheet: View {
    @Environment(AppModel.self) private var model
    @State private var passphrase = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch model.importFlow.phase {
            case .idle:
                EmptyView()
            case .passphrase(let retry):
                heading("This backup is locked")
                message("Enter the passphrase you set in the Android app’s backup settings.")
                SecureField("Passphrase", text: $passphrase)
                    .onSubmit(submit)
                if retry {
                    Text("Wrong passphrase. Try again.")
                        .yomiText(YomiTheme.bodyS)
                        .foregroundStyle(YomiTheme.Palette.danger.color)
                }
                buttons {
                    Button("Cancel", role: .cancel) { model.dismissImport() }
                        .keyboardShortcut(.cancelAction)
                    Button("Import", action: submit)
                        .keyboardShortcut(.defaultAction)
                        .disabled(passphrase.isEmpty)
                }
            case .importing:
                heading("Importing your library…")
                ProgressView()
                    .progressViewStyle(.linear)
                message("Titles, chapters and reading progress are merged into this Mac’s library.")
            case .finished(let summary):
                heading("Import complete")
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                    row("Titles", summary.mangaCount)
                    row("Categories", summary.categories.count)
                    row("Chapters read", summary.readChapterCount)
                }
                buttons {
                    Button("Done") { model.dismissImport() }
                        .keyboardShortcut(.defaultAction)
                }
            case .failed(let error):
                heading("Couldn’t import the backup")
                message(error)
                    .textSelection(.enabled)
                buttons {
                    Button("OK") { model.dismissImport() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 420, alignment: .leading)
        .interactiveDismissDisabled(model.importFlow.phase == .importing)
    }

    private func submit() {
        guard !passphrase.isEmpty else { return }
        model.submitPassphrase(passphrase)
        passphrase = ""
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .yomiText(YomiTheme.title)
            .foregroundStyle(YomiTheme.Palette.text1.color)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .yomiText(YomiTheme.bodyS)
            .foregroundStyle(YomiTheme.Palette.text2.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ label: String, _ count: Int) -> some View {
        GridRow {
            Text(label)
                .yomiText(YomiTheme.label)
                .foregroundStyle(YomiTheme.Palette.text1.color)
            Text(count, format: .number)
                .font(Font(YomiTheme.nsFont(.mono, size: 13, weight: 400)))
                .foregroundStyle(YomiTheme.Palette.text2.color)
        }
    }

    private func buttons<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack {
            Spacer()
            content()
        }
        .padding(.top, 6)
    }
}
