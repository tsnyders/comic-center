import SwiftUI

/// The 30 Yomi UI icons: Tabler 24-box outline geometry (stroke 1.75, round caps),
/// outlined into template vector images in Assets.xcassets/Icons.
/// Regenerate with scripts/generate_assets.py.
enum YomiIcon: String, CaseIterable {
    case arrows = "i-arrows"
    case bell = "i-bell"
    case book = "i-book"
    case bookmark = "i-bookmark"
    case check = "i-check"
    case chevronDown = "i-chevron-down"
    case chevronLeft = "i-chevron-left"
    case chevronRight = "i-chevron-right"
    case clock = "i-clock"
    case cloud = "i-cloud"
    case columns = "i-columns"
    case compass = "i-compass"
    case dots = "i-dots"
    case download = "i-download"
    case filter = "i-filter"
    case folder = "i-folder"
    case grid = "i-grid"
    case list = "i-list"
    case moon = "i-moon"
    case play = "i-play"
    case plus = "i-plus"
    case search = "i-search"
    case settings = "i-settings"
    case share = "i-share"
    case sidebar = "i-sidebar"
    case stack = "i-stack"
    case star = "i-star"
    case textsize = "i-textsize"
    case user = "i-user"
    case x = "i-x"
}

extension Image {
    /// A Yomi icon. It is a template image, so it takes the foreground style.
    init(_ icon: YomiIcon) {
        self.init(icon.rawValue, bundle: .main)
    }
}
