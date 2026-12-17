import SwiftUI
import YomiCore

extension LibraryItem {
    /// "Ch 142" for the last chapter read, nil before the first read.
    var lastChapterText: String? {
        lastChapterNumber.map { "Ch " + $0.formatted(.number.grouping(.never).precision(.fractionLength(0...2))) }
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

/// A grid card: 2:3 cover with the unread badge, title, then source and last chapter.
struct LibraryCoverCard: View {
    let item: LibraryItem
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
    let item: LibraryItem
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
