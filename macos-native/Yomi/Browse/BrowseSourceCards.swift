import SwiftUI
import YomiCore

/// The sources as gradient cards (.y-source-card) that wrap onto more rows as sources are
/// added; clicking one selects it.
struct BrowseSourceCards: View {
    let selectedID: String
    let select: (String) -> Void
    @AppStorage(YomiSettings.showsNSFWSourcesKey) private var showsNSFW = false

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 14)], spacing: 14) {
            ForEach(OnlineSources.browsable(showingNSFW: showsNSFW), id: \.id) { source in
                Button { select(source.id) } label: {
                    BrowseSourceCard(name: source.name, look: .of(source.id), isSelected: source.id == selectedID)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(source.id == selectedID ? .isSelected : [])
            }
        }
    }
}

/// A source's card colours and line, from the design's gradients.
struct BrowseSourceLook {
    let colors: [Color]
    let caption: String

    static func of(_ sourceID: String) -> Self {
        switch sourceID {
        case "mangadex_en_v5": Self(colors: [Color(rgb: 0x2DD4BF), Color(rgb: 0x0E7490)], caption: "Multi-language · Genres")
        case "asurascans_en": Self(colors: [Color(rgb: 0xFF6A3D), Color(rgb: 0xC0264E)], caption: "Manhwa · English")
        case "all_manga_en": Self(colors: [Color(rgb: 0x60A5FA), Color(rgb: 0x1D4ED8)], caption: "Manga · English")
        case "mangataro_en": Self(colors: [Color(rgb: 0xFBBF24), Color(rgb: 0xC2410C)], caption: "Manga · Genres")
        case "thunderscans_en": Self(colors: [Color(rgb: 0x38BDF8), Color(rgb: 0x1D4ED8)], caption: "Manhua · Genres")
        case "mangapill_en": Self(colors: [Color(rgb: 0x4ADE80), Color(rgb: 0x15803D)], caption: "Manga · Genres")
        case "demonicscans_en": Self(colors: [Color(rgb: 0xA78BFA), Color(rgb: 0x5B21B6)], caption: "Manhwa · English")
        case "manhuaplus_en": Self(colors: [Color(rgb: 0xF87171), Color(rgb: 0xB91C1C)], caption: "Manhua · Genres")
        case "manhwatop_en": Self(colors: [Color(rgb: 0xFB923C), Color(rgb: 0x9A3412)], caption: "Manhwa · 18+")
        case "toonily_en": Self(colors: [Color(rgb: 0xE879F9), Color(rgb: 0x86198F)], caption: "Webtoon · 18+")
        case "mangakakalot_en": Self(colors: [Color(rgb: 0x2DD4BF), Color(rgb: 0x115E59)], caption: "Manga · 18+")
        case "natomanga_en": Self(colors: [Color(rgb: 0x818CF8), Color(rgb: 0x3730A3)], caption: "Manga · 18+")
        case "weebcentral_en": Self(colors: [Color(rgb: 0xA3E635), Color(rgb: 0x3F6212)], caption: "Manga · 18+")
        case "flamecomics_en": Self(colors: [Color(rgb: 0xFBBF24), Color(rgb: 0xC2410C)], caption: "Manhwa · Scans")
        case "webtoons_en": Self(colors: [Color(rgb: 0x4ADE80), Color(rgb: 0x166534)], caption: "Webtoon · Official")
        case "mangatown_en": Self(colors: [Color(rgb: 0x60A5FA), Color(rgb: 0x1E3A8A)], caption: "Manga · Classic")
        default: Self(colors: [Color(rgb: 0xF472B6), Color(rgb: 0x9D174D)], caption: "Source")
        }
    }
}

private struct BrowseSourceCard: View {
    let name: String
    let look: BrowseSourceLook
    let isSelected: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: YomiTheme.Radius.lg, style: .continuous)
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .yomiText(YomiTheme.title)
                .foregroundStyle(.white)
            Text(look.caption)
                .yomiText(YomiTheme.labelSm)
                .foregroundStyle(.white.opacity(0.7))
        }
        .lineLimit(1)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 116, alignment: .bottomLeading)
        .background(LinearGradient(colors: look.colors, startPoint: .topLeading, endPoint: .bottomTrailing), in: shape)
        .overlay { shape.strokeBorder(.white.opacity(isSelected ? 0.95 : 0), lineWidth: 2.5) }
        .overlay(alignment: .topTrailing) {
            if isSelected {
                Image(YomiIcon.check)
                    .resizable()
                    .frame(width: 12, height: 12)
                    .foregroundStyle(look.colors[1])
                    .padding(6)
                    .background(.white, in: Circle())
                    .padding(12)
            }
        }
        .opacity(isSelected ? 1 : 0.82)
        .contentShape(shape)
    }
}

private extension Color {
    /// A colour from a 0xRRGGBB literal, as the design's CSS gives them.
    init(rgb: UInt32) {
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255)
    }
}
