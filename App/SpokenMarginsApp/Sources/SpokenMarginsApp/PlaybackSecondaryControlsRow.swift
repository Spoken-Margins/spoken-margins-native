import SwiftUI

/// A row of the player's secondary controls: since #6166 only Now's row in the landscape split (speed, Export, Mark
/// complete); upright, nothing sits under the transport. Each item keeps its ideal width on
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
/// item. It uses the chapter row's "Next in queue" symbol and spoken name. Since #6166 it is an icon at the right end of
/// Now's transport, shown only while the chapter row isn't offering Next in queue itself.
/// A touch and hold shows its name full size (#5753).
struct PlaybackQueueNextButton: View {
    static let identifier = "playback.queueNext.button"

    /// The queued item's title, read by VoiceOver as the control's value.
    let queuedTitle: String
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        button {
            Image(systemName: PlaybackChapterRowView.nextInQueueSymbol)
                .frame(minWidth: TapTarget.minimum, minHeight: TapTarget.minimum)
                .contentShape(Rectangle())
        }
        .accessibilityShowsLargeContentViewer {
            Label("Next in queue", systemImage: PlaybackChapterRowView.nextInQueueSymbol)
        }
        .fixedSize(horizontal: true, vertical: false)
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
