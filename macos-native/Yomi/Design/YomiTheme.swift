import AppKit
import SwiftUI

/// Yomi Glass design tokens (tokens.json, Glass block of components/bundle.css).
/// Colours are asset-catalog colours with the `glass` value for Any and
/// `glass-dark` for Dark, so they follow the system appearance.
/// Where system Liquid Glass and the CSS disagree, use the system material
/// (`.glassEffect`, `.buttonStyle(.glass)`) and these tokens for layout, type and colour.
enum YomiTheme {
    // MARK: Colours

    enum Palette: String, CaseIterable {
        case canvas
        case surface1 = "surface-1", surface2 = "surface-2", surface3 = "surface-3"
        case surfaceSunken = "surface-sunken", navPill = "nav-pill"
        case ivory
        case text1 = "text-1", text2 = "text-2", text3 = "text-3", text4 = "text-4"
        case border1 = "border-1", border2 = "border-2", border3 = "border-3", border4 = "border-4"
        case signal
        case signalHover = "signal-hover", signalPress = "signal-press"
        case signalSubtle = "signal-subtle", onSignal = "on-signal"
        case art, artSubtle = "art-subtle", artLine = "art-line", onArt = "on-art"
        case unread, downloaded, warning, info, danger
        case readerBlack = "reader-black", readerDim = "reader-dim"
        case readerWhite = "reader-white", readerSepia = "reader-sepia"
        case scrimStrong = "scrim-strong", scrimCanvas = "scrim-canvas"
        case glassFill = "glass-fill", glassFillStrong = "glass-fill-strong"
        case glassStroke = "glass-stroke", glassEdge = "glass-edge"

        var color: Color { Color(rawValue, bundle: .main) }
    }

    // MARK: Radii (Glass values: Apple's rounder corners)

    enum Radius {
        static let xs: CGFloat = 8
        static let sm: CGFloat = 10
        static let cover: CGFloat = 10
        static let md: CGFloat = 14
        static let lg: CGFloat = 20
        static let xl: CGFloat = 28
        static let pill: CGFloat = 999
        static let window: CGFloat = 12
    }

    // MARK: Type scale

    struct TextStyle {
        enum Family { case sans, mono }
        let family: Family
        let size: CGFloat
        let weight: CGFloat
        /// Letter spacing in points.
        let tracking: CGFloat
        /// Line height as a multiple of the font size; nil means the font's default.
        let lineHeight: CGFloat?
        var uppercase = false

        var font: Font { Font(YomiTheme.nsFont(family, size: size, weight: weight)) }
    }

    // Glass weights: display 700, title 650, label 600 (bundle.css Glass block).
    static let displayXl = TextStyle(family: .sans, size: 56, weight: 700, tracking: -2.5, lineHeight: 0.92)
    static let displayL = TextStyle(family: .sans, size: 44, weight: 700, tracking: -2, lineHeight: 0.96)
    static let displayM = TextStyle(family: .sans, size: 36, weight: 700, tracking: -1.5, lineHeight: 1.0)
    static let displayS = TextStyle(family: .sans, size: 28, weight: 700, tracking: -1, lineHeight: 1.05)
    static let hero = TextStyle(family: .sans, size: 22, weight: 700, tracking: -0.5, lineHeight: 1.1)
    static let section = TextStyle(family: .sans, size: 22, weight: 650, tracking: -0.5, lineHeight: 1.15)
    static let title = TextStyle(family: .sans, size: 18, weight: 650, tracking: -0.3, lineHeight: 1.2)
    static let nav = TextStyle(family: .sans, size: 17, weight: 600, tracking: -0.2, lineHeight: nil)
    static let labelXl = TextStyle(family: .sans, size: 14, weight: 600, tracking: -0.1, lineHeight: 1.2)
    static let label = TextStyle(family: .sans, size: 13, weight: 500, tracking: 0, lineHeight: nil)
    static let labelSm = TextStyle(family: .sans, size: 11, weight: 500, tracking: 0.1, lineHeight: nil)
    static let overline = TextStyle(family: .sans, size: 10, weight: 600, tracking: 0.8, lineHeight: nil, uppercase: true)
    static let button = TextStyle(family: .sans, size: 14, weight: 600, tracking: 0.1, lineHeight: nil)
    static let bodyL = TextStyle(family: .sans, size: 16, weight: 400, tracking: -0.1, lineHeight: 1.65)
    static let body = TextStyle(family: .sans, size: 15, weight: 400, tracking: 0, lineHeight: 1.6)
    static let bodyS = TextStyle(family: .sans, size: 13, weight: 400, tracking: 0, lineHeight: 1.55)
    static let caption = TextStyle(family: .sans, size: 11, weight: 400, tracking: 0, lineHeight: nil)
    static let meta = TextStyle(family: .mono, size: 11, weight: 400, tracking: 1.2, lineHeight: nil, uppercase: true)
    static let metaSm = TextStyle(family: .mono, size: 9, weight: 400, tracking: 1, lineHeight: nil, uppercase: true)

    /// Hanken Grotesk is a variable font (wght 300–800), so any weight is exact.
    /// Space Mono ships Regular and Bold only. Fonts load from Resources/Fonts
    /// through ATSApplicationFontsPath in Info.plist.
    static func nsFont(_ family: TextStyle.Family, size: CGFloat, weight: CGFloat) -> NSFont {
        let font: NSFont?
        switch family {
        case .sans:
            let wght = 0x7767_6874 // 'wght' axis tag
            let descriptor = NSFontDescriptor(name: "HankenGrotesk-Regular", size: size)
                .addingAttributes([.variation: [wght: weight]])
            font = NSFont(descriptor: descriptor, size: size)
        case .mono:
            font = NSFont(name: weight >= 600 ? "SpaceMono-Bold" : "SpaceMono-Regular", size: size)
        }
        return font ?? .systemFont(ofSize: size, weight: NSFont.Weight(rawValue: (weight - 400) / 500))
    }
}

extension View {
    /// Applies a Yomi text style: font, tracking, line height and case.
    func yomiText(_ style: YomiTheme.TextStyle) -> some View {
        font(style.font)
            .tracking(style.tracking)
            // SwiftUI can only add leading; ~1.2 is the font's natural line height.
            .lineSpacing(style.lineHeight.map { max(0, ($0 - 1.2) * style.size) } ?? 0)
            .textCase(style.uppercase ? .uppercase : nil)
    }
}
