import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case library, history, browse, updates, settings

    var id: Self { self }

    var title: String {
        switch self {
        case .library: "Library"
        case .history: "History"
        case .browse: "Browse"
        case .updates: "Updates"
        case .settings: "Settings"
        }
    }

    var icon: YomiIcon {
        switch self {
        case .library: .book
        case .history: .clock
        case .browse: .compass
        case .updates: .bell
        case .settings: .settings
        }
    }
}

/// Step 0 shell: the system sidebar (Liquid Glass on macOS 26) with the five
/// sections and a placeholder detail for each.
struct RootView: View {
    @State private var selection: AppSection? = .library

    var body: some View {
        NavigationSplitView {
            List(AppSection.allCases, selection: $selection) { section in
                Label {
                    Text(section.title)
                } icon: {
                    // Sidebar icons are 18pt in signal colour (.g-side__item .y-icon--sm).
                    Image(section.icon)
                        .resizable()
                        .frame(width: 18, height: 18)
                        .foregroundStyle(YomiTheme.Palette.signal.color)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 232)
        } detail: {
            SectionPlaceholder(section: selection ?? .library)
        }
    }
}

private struct SectionPlaceholder: View {
    let section: AppSection

    var body: some View {
        VStack(spacing: 16) {
            Image(section.icon)
                .resizable()
                .frame(width: 44, height: 44)
                .foregroundStyle(YomiTheme.Palette.signal.color)
            Text(section.title)
                .yomiText(YomiTheme.displayS)
                .foregroundStyle(YomiTheme.Palette.text1.color)
            Text("Coming in a later step")
                .yomiText(YomiTheme.meta)
                .foregroundStyle(YomiTheme.Palette.text2.color)
            if section == .settings {
                SettingsLink {
                    Text("Open Settings…")
                }
                .buttonStyle(.glass)
            }
        }
        .padding(32)
        .glassEffect(.regular, in: .rect(cornerRadius: YomiTheme.Radius.lg))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(YomiTheme.Palette.canvas.color)
        .navigationTitle(section.title)
        .toolbar {
            ToolbarItem {
                Button {} label: {
                    Label { Text("Search") } icon: { Image(YomiIcon.search) }
                }
            }
        }
    }
}
