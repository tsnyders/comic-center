import SwiftUI

/// A section with nothing to show yet: icon, title, one line and optional actions.
struct EmptyStateView<Actions: View>: View {
    let icon: YomiIcon
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 12) {
            Image(icon)
                .resizable()
                .frame(width: 44, height: 44)
                .foregroundStyle(YomiTheme.Palette.signal.color)
                .padding(.bottom, 4)
            Text(title)
                .yomiText(YomiTheme.section)
                .foregroundStyle(YomiTheme.Palette.text1.color)
            Text(message)
                .yomiText(YomiTheme.bodyS)
                .foregroundStyle(YomiTheme.Palette.text2.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            actions
                .padding(.top, 8)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(YomiTheme.Palette.canvas.color)
    }
}

extension EmptyStateView where Actions == EmptyView {
    init(icon: YomiIcon, title: String, message: String) {
        self.init(icon: icon, title: title, message: message) { EmptyView() }
    }
}
