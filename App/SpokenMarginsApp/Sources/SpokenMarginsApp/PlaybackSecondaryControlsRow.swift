import SwiftUI

/// The rate, Sleep and More row under the player's transport. Each item keeps its ideal width on
/// one line: the row is offered less width than it needs, and at 2.00× the wider rate text made
/// "Sleep" wrap mid-word ("Sle" / "ep", #221 lane). The `.fixedSize` is on each row variant, so a
/// `ViewThatFits` around two variants measures each one's ideal width (#5357).
///
/// The row's text and symbols stop growing at accessibility3. A row that can't shrink, at accessibility5, came to about
/// 381 pt with Library, the speed, Share and More alone, past both edges of a 375 pt iPhone SE (#5501); at accessibility3
/// it is well inside. The cap is below accessibility sizes a no-op.
struct PlaybackSecondaryControlsRow<Content: View>: View {
    static var largestTypeSize: DynamicTypeSize { .accessibility3 }

    var spacing: CGFloat = 24
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: spacing) {
            content
        }
        .font(.subheadline.weight(.medium))
        .lineLimit(1)
        .dynamicTypeSize(...Self.largestTypeSize)
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// The dock's Next control (#5357): starts the first queued item through the queue's own path, from any chapter of any
/// item. It uses the chapter row's "Next in queue" symbol and spoken name; the word on screen is "Next", not "Play Next",
/// which in item menus means "put first in the queue" (#3914).
/// Its `.line` style, drawn at accessibility sizes, stops growing at accessibility3 like the row above it (#5753).
struct PlaybackQueueNextButton: View {
    enum Style {
        /// Icon and "Next", in the row's words layout.
        case words
        /// The icon alone, in the row's icons layout.
        case icon
        /// A full-width line of its own under the row, at accessibility sizes.
        case line
    }

    static let identifier = "playback.queueNext.button"

    let style: Style
    /// The queued item's title, read by VoiceOver as the control's value.
    let queuedTitle: String
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        switch style {
        case .words:
            button { Label("Next", systemImage: PlaybackChapterRowView.nextInQueueSymbol).minimumTapTarget() }
                .fixedSize(horizontal: true, vertical: false)
        case .icon:
            button {
                Image(systemName: PlaybackChapterRowView.nextInQueueSymbol)
                    .frame(minWidth: TapTarget.minimum, minHeight: TapTarget.minimum)
                    .contentShape(Rectangle())
            }
            .fixedSize(horizontal: true, vertical: false)
        case .line:
            button {
                Label("Next in queue", systemImage: PlaybackChapterRowView.nextInQueueSymbol)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.bordered)
            .tint(.white)
            .font(.subheadline.weight(.medium))
            // The line stops growing at the row's cap, so "Next in queue" fits whole on a 375 pt phone at accessibility5
            // instead of being cut to "Next in q…" (#5753). The scale floor is only for narrower windows and Bold Text,
            // the same pair as the Export and Share line. A hold shows the words full size, as on the capped icon row.
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .dynamicTypeSize(...PlaybackSecondaryControlsRow<EmptyView>.largestTypeSize)
            .accessibilityShowsLargeContentViewer {
                Label("Next in queue", systemImage: PlaybackChapterRowView.nextInQueueSymbol)
            }
        }
    }

    private func button<L: View>(@ViewBuilder _ label: () -> L) -> some View {
        Button(action: action, label: label)
            .disabled(isDisabled)
            .opacity(isDisabled ? 0.35 : 1)
            .accessibilityLabel("Next in queue")
            .accessibilityValue(queuedTitle)
            .accessibilityHint("Starts it now. What is playing now keeps its place.")
            .accessibilityIdentifier(Self.identifier)
    }
}
