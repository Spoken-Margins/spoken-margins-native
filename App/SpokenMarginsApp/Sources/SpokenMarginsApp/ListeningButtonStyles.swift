import SwiftUI

/// The two button looks on the listening green: the friend's arrival preview and the pinned Margin card share them, so the
/// lime "Start with unheard Margins" leads to a lime "Skip to Sam now" (#5707). Pressed draws the whole button at 0.7 and
/// disabled at 0.45; only whole-view opacity, so no new colour pair. Width belongs to the call site: a style sets only a
/// 44 pt minimum height.
struct ListeningPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .padding(.horizontal, ListeningButtonMetrics.primarySidePadding)
            .frame(minHeight: TapTarget.minimum)
            .foregroundStyle(AppColors.interjectText)
            .background(AppColors.listeningAccent, in: RoundedRectangle(cornerRadius: 12))
            .opacity(ListeningButtonMetrics.opacity(pressed: configuration.isPressed, enabled: isEnabled))
    }
}

struct ListeningSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .padding(.horizontal, ListeningButtonMetrics.secondarySidePadding)
            .frame(minHeight: TapTarget.minimum)
            .foregroundStyle(.white)
            .background(AppColors.watchControl, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(AppColors.watchSecondary.opacity(0.24)))
            .opacity(ListeningButtonMetrics.opacity(pressed: configuration.isPressed, enabled: isEnabled))
    }
}

/// The styles' numbers, which the pinned card's layout test measures titles with.
enum ListeningButtonMetrics {
    static let primarySidePadding: CGFloat = 16
    static let secondarySidePadding: CGFloat = 14

    static func opacity(pressed: Bool, enabled: Bool) -> Double {
        enabled ? (pressed ? 0.7 : 1) : 0.45
    }
}
