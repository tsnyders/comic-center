import SwiftUI
import YomiCore

/// A History or Updates row, in the Library list row's style: small cover, the title (a link
/// to the title screen), the chapter, the source and a time. Clicking the rest of the row
/// is the caller's (the reader opens).
struct ChapterActivityRow: View {
    let manga: MangaRecord
    let chapter: ChapterRecord
    let time: Date?
    /// Read chapters in Updates are drawn quieter, as in the title's chapter list.
    var isDimmed = false
    let openTitle: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 14) {
            CoverImage(url: manga.coverURL, sourceID: manga.sourceID)
                .frame(width: 36, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 2) {
                Button(action: openTitle) {
                    Text(manga.title)
                        .yomiText(YomiTheme.labelXl)
                        .foregroundStyle(YomiTheme.Palette.text1.color)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("Open \(manga.title)")
                Text(chapter.readerTitle)
                    .yomiText(YomiTheme.labelSm)
                    .foregroundStyle(isDimmed ? YomiTheme.Palette.text3.color : YomiTheme.Palette.text2.color)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Text(SourceRegistry.name(of: manga.sourceID))
                .yomiText(YomiTheme.label)
                .foregroundStyle(YomiTheme.Palette.text3.color)
                .lineLimit(1)
                .frame(width: 120, alignment: .leading)
            Text(time?.formatted(date: .omitted, time: .shortened) ?? "")
                .font(Font(YomiTheme.nsFont(.mono, size: 11, weight: 400)))
                .foregroundStyle(YomiTheme.Palette.text3.color)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: YomiTheme.Radius.sm)
                .fill(isHovered ? YomiTheme.Palette.signalSubtle.color : .clear)
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

/// A day header over History and Updates rows: "Today", "Yesterday", or the date.
struct DaySectionHeader: View {
    let day: Date

    var body: some View {
        Text(DaySection<Int>.title(for: day))
            .yomiText(YomiTheme.meta)
            .foregroundStyle(YomiTheme.Palette.text2.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 6)
            .background(YomiTheme.Palette.canvas.color)
            .accessibilityAddTraits(.isHeader)
    }
}

/// History and Updates rows grouped by day, with the day headers pinned while scrolling.
struct DaySectionList<Item: Identifiable, Row: View>: View {
    let sections: [DaySection<Item>]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2, pinnedViews: [.sectionHeaders]) {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.items) { row($0) }
                    } header: {
                        DaySectionHeader(day: section.day)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
        }
    }
}
