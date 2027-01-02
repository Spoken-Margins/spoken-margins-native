import SessionKit
import SwiftUI

/// A summary or transcription failure about what's playing, as a short orange line at the top of the playback
/// screen instead of a banner over the title (#430). It floats above Next Margin's place and moves nothing (#7112). The icon's shape tells an error (octagon) from a
/// warning (triangle), so orange carries no meaning alone. Retry keeps its name, and the full message
/// stays on the item.
struct PlaybackFeedbackTagView: View {
    @EnvironmentObject private var model: Gate1AppModel
    let event: UserFeedbackEvent
    let tag: PlaybackFeedbackTag

    var body: some View {
        HStack(spacing: 4) {
            Label {
                Text(tag.text)
                    .lineLimit(2) // two lines at xxxLarge, the largest it is drawn at, are no taller than its buttons
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: tag.isFailure ? "xmark.octagon" : "exclamationmark.triangle")
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.orange)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("playback.feedbackTag")

            if tag.offersRetry, let retry = event.retry {
                Text("·")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Button {
                    model.dismissFeedback(id: event.id)
                    retry.action()
                } label: {
                    Text("Retry")
                        .font(.caption.weight(.semibold))
                        .underline()
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.orange)
                .accessibilityIdentifier("playback.feedbackTag.retry")
            }

            Spacer(minLength: 0)

            // Always a way to put it away: it floats over the page (#7112).
            Group {
                Button {
                    model.dismissFeedback(id: event.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppColors.watchSecondary)
                .accessibilityLabel(tag.isFailure ? "Dismiss" : "Close")
                .accessibilityIdentifier("playback.feedbackTag.dismiss")
            }
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .contain)
    }

    /// The tag as the player places it, its gaps included.
    var overPage: some View {
        padding(.horizontal, 12).cardOverPage(cornerRadius: 12)
    }

    /// How tall `overPage` is, whatever the tag says and at every text size: its 44 pt buttons and the gaps. Where it goes is
    /// decided from this before it is drawn, so it never has to move once measured (#7112).
    static let placeHeight = 44 + CGFloat(NowCardRoom.gapAbove + NowCardRoom.gapAbovePill)
}
