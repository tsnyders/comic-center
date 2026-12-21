import SwiftUI
import YomiCore

extension LibraryEntry {
    /// "Ch 142" for the last chapter read, nil before the first read.
    var lastChapterText: String? {
        lastChapterNumber.map { "Ch " + $0.formatted(.number.grouping(.never).precision(.fractionLength(0...2))) }
    }

    /// What VoiceOver reads after the title: unread count, downloaded, source, last chapter read.
    func accessibilityValue(isDownloaded: Bool) -> String {
        let unread = unreadCount > 0 ? "\(unreadCount) unread" : "All read"
        let last = lastChapterText.map { "last read \($0)" } ?? "not started"
        let parts: [String?] = [unread, isDownloaded ? "downloaded" : nil, SourceRegistry.name(of: sourceID), last]
        return parts.compactMap(\.self).joined(separator: ", ")
    }

    /// The card caption: source, then the last chapter read.
    var caption: String {
        [SourceRegistry.name(of: sourceID), lastChapterText].compactMap(\.self).joined(separator: " · ")
    }
}

/// The unread count on a cover (.y-badge): Space Mono bold on the unread colour.
struct UnreadBadge: View {
    let count: Int

    var body: some View {
        Text(count, format: .number)
            .font(Font(YomiTheme.nsFont(.mono, size: 11, weight: 700)))
            .foregroundStyle(YomiTheme.Palette.onArt.color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(YomiTheme.Palette.unread.color, in: RoundedRectangle(cornerRadius: YomiTheme.Radius.xs))
    }
}

/// A small downloaded mark: some chapters of the title read offline.
struct DownloadedBadge: View {
    var body: some View {
        Image(YomiIcon.download)
            .resizable()
            .frame(width: 10, height: 10)
            .foregroundStyle(YomiTheme.Palette.canvas.color)
            .frame(width: 20, height: 20)
            .background(YomiTheme.Palette.downloaded.color, in: Circle())
            .help("Has downloaded chapters")
            .accessibilityLabel("Downloaded")
    }
}

/// A grid card: 2:3 cover with the unread and downloaded badges, title, then source and last chapter.
struct LibraryCoverCard: View {
    let item: LibraryEntry
    var isDownloaded = false
    var isFocused = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: YomiTheme.Radius.cover)
        VStack(alignment: .leading, spacing: 0) {
            CoverImage(url: item.coverURL, sourceID: item.sourceID)
                .aspectRatio(2 / 3, contentMode: .fit)
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(
                        isFocused ? YomiTheme.Palette.signal.color : YomiTheme.Palette.border1.color,
                        lineWidth: isFocused ? 3 : 0.5)
                }
                .overlay(alignment: .topTrailing) {
                    if item.unreadCount > 0 {
                        UnreadBadge(count: item.unreadCount).padding(8)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isDownloaded { DownloadedBadge().padding(8) }
                }
                // A shape's shadow is cheap; a shadow on the image would render offscreen.
                .background(shape.fill(YomiTheme.Palette.surface2.color).shadow(color: .black.opacity(0.14), radius: 6, y: 3))
            Text(item.title)
                .font(Font(YomiTheme.nsFont(.sans, size: 13, weight: 600)))
                .foregroundStyle(YomiTheme.Palette.text1.color)
                .lineLimit(1)
                .padding(.top, 8)
            Text(item.caption)
                .yomiText(YomiTheme.labelSm)
                .foregroundStyle(YomiTheme.Palette.text2.color)
                .lineLimit(1)
                .padding(.top, 1)
        }
        .contentShape(Rectangle())
    }
}

/// A list row: small cover, title and source, last chapter, last read, unread badge.
struct LibraryListRow: View {
    let item: LibraryEntry
    var isDownloaded = false
    var isFocused = false

    var body: some View {
        HStack(spacing: 14) {
            CoverImage(url: item.coverURL, sourceID: item.sourceID)
                .frame(width: 36, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .yomiText(YomiTheme.labelXl)
                    .foregroundStyle(YomiTheme.Palette.text1.color)
                    .lineLimit(1)
                Text(SourceRegistry.name(of: item.sourceID))
                    .yomiText(YomiTheme.labelSm)
                    .foregroundStyle(YomiTheme.Palette.text2.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Text(item.lastChapterText ?? "Not started")
                .yomiText(YomiTheme.label)
                .foregroundStyle(YomiTheme.Palette.text2.color)
                .frame(width: 96, alignment: .leading)
            Text(item.lastReadAt?.formatted(.relative(presentation: .named)) ?? "—")
                .yomiText(YomiTheme.label)
                .foregroundStyle(YomiTheme.Palette.text3.color)
                .frame(width: 120, alignment: .leading)
            Group {
                if isDownloaded { DownloadedBadge() }
            }
            .frame(width: 24)
            Group {
                if item.unreadCount > 0 { UnreadBadge(count: item.unreadCount) }
            }
            .frame(width: 48, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: YomiTheme.Radius.sm)
                .fill(isFocused ? YomiTheme.Palette.signalSubtle.color : .clear)
        }
        .contentShape(Rectangle())
    }
}

/// A continue-reading card (the design's Continue strip): cover, "Continue · Ch N", the title,
/// source and unread count, read progress, and a Resume button. Content, so a plain surface;
/// only the button is glass.
struct ContinueReadingCard: View {
    let item: LibraryEntry
    let resume: () -> Void

    private var progress: Double {
        item.chapterCount > 0 ? Double(item.readCount) / Double(item.chapterCount) : 0
    }

    var body: some View {
        HStack(spacing: 20) {
            CoverImage(url: item.coverURL, sourceID: item.sourceID)
                .frame(width: 92, height: 138)
                .clipShape(RoundedRectangle(cornerRadius: YomiTheme.Radius.cover))
            VStack(alignment: .leading, spacing: 0) {
                Text(["Continue", item.lastChapterText].compactMap(\.self).joined(separator: " · "))
                    .yomiText(YomiTheme.meta)
                    .foregroundStyle(YomiTheme.Palette.signal.color)
                Text(item.title)
                    .font(Font(YomiTheme.nsFont(.sans, size: 26, weight: 700)))
                    .tracking(-0.8)
                    .foregroundStyle(YomiTheme.Palette.text1.color)
                    .lineLimit(1)
                    .padding(.top, 4)
                Text("\(SourceRegistry.name(of: item.sourceID)) · \(item.unreadCount) unread")
                    .yomiText(YomiTheme.labelSm)
                    .foregroundStyle(YomiTheme.Palette.text2.color)
                    .lineLimit(1)
                    .padding(.top, 2)
                HStack(spacing: 10) {
                    ProgressBar(value: progress)
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                        .yomiText(YomiTheme.metaSm)
                        .foregroundStyle(YomiTheme.Palette.text2.color)
                }
                .frame(maxWidth: 360)
                .padding(.top, 12)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: resume) {
                Label("Resume", image: YomiIcon.play.rawValue)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .tint(YomiTheme.Palette.signal.color)
        }
        .padding(14)
        .background(YomiTheme.Palette.surface1.color, in: RoundedRectangle(cornerRadius: YomiTheme.Radius.lg))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Continue \(item.title)")
    }
}

/// The design's 3pt progress line: art colour over text-4.
struct ProgressBar: View {
    let value: Double

    var body: some View {
        Capsule()
            .fill(YomiTheme.Palette.text4.color)
            .frame(height: 3)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(YomiTheme.Palette.art.color)
                        .frame(width: proxy.size.width * min(max(value, 0), 1))
                }
            }
            .accessibilityHidden(true)
    }
}
