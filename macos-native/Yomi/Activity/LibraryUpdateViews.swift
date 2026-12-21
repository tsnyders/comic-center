import SwiftUI
import YomiCore

/// The Updates toolbar control: Update Library, or while it runs its progress and Stop.
struct LibraryUpdateButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.isUpdatingLibrary, let progress = model.libraryUpdate {
            HStack(spacing: 8) {
                ProgressView(value: progress.fraction)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                Text("\(progress.done) of \(progress.total)")
                    .font(Font(YomiTheme.nsFont(.mono, size: 11, weight: 400)))
                    .foregroundStyle(YomiTheme.Palette.text2.color)
                    .monospacedDigit()
                Button("Stop", action: model.stopLibraryUpdate)
                    .help("Stop Updating")
            }
            .padding(.horizontal, 6)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Updating library, \(progress.done) of \(progress.total)")
        } else {
            Button(action: model.updateLibrary) {
                Label("Update Library", systemImage: "arrow.clockwise")
            }
            .help("Update Library (⌘⇧R)")
            .disabled(model.database == nil || model.libraryCount == 0)
        }
    }
}

/// Under the toolbar after a run with failures or skipped titles: a summary and View Details.
struct LibraryUpdateBanner: View {
    let report: LibraryUpdateProgress
    let showDetails: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(YomiTheme.Palette.warning.color)
            Text(report.summary)
                .yomiText(YomiTheme.label)
                .foregroundStyle(YomiTheme.Palette.text1.color)
            Spacer(minLength: 12)
            Button("View Details", action: showDetails)
                .buttonStyle(.glass)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(YomiTheme.Palette.surface1.color, in: RoundedRectangle(cornerRadius: YomiTheme.Radius.md))
        .padding(.horizontal, 24)
        .padding(.top, 12)
    }
}

/// The last run's failures, one per title with the reason, and the skipped count.
struct LibraryUpdateReportSheet: View {
    let report: LibraryUpdateProgress
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Update Library")
                .yomiText(YomiTheme.section)
                .foregroundStyle(YomiTheme.Palette.text1.color)
            Text(report.summary)
                .yomiText(YomiTheme.bodyS)
                .foregroundStyle(YomiTheme.Palette.text2.color)
            if !report.failures.isEmpty {
                List(report.failures) { failure in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(failure.title)
                            .yomiText(YomiTheme.label)
                            .foregroundStyle(YomiTheme.Palette.text1.color)
                        Text(failure.message)
                            .yomiText(YomiTheme.labelSm)
                            .foregroundStyle(YomiTheme.Palette.text2.color)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                }
                .frame(minHeight: 180)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

extension LibraryUpdateProgress {
    /// "2 titles couldn’t be updated. 1 title’s source isn’t on this Mac."
    var summary: String {
        var parts: [String] = []
        if !failures.isEmpty {
            parts.append(failures.count == 1 ? "1 title couldn’t be updated." : "\(failures.count) titles couldn’t be updated.")
        }
        if skipped > 0 {
            parts.append(skipped == 1
                ? "1 title was skipped: its source isn’t on this Mac."
                : "\(skipped) titles were skipped: their sources aren’t on this Mac.")
        }
        if parts.isEmpty { parts.append(newChapters == 1 ? "1 new chapter." : "\(newChapters) new chapters.") }
        return parts.joined(separator: " ")
    }
}
