import SessionKit
import SwiftUI

/// Persistent information only. Retry remains on the individual Margin.
struct PlaybackMarginTranscriptionStatusView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let status: PlaybackMarginTranscriptionStatus
    /// One line at every size: the Now pane's header on its side as the one pane line (#5490 Design, Screen 1).
    var singleLine = false
    /// The most lines at the accessibility sizes, where the line has a kept room (#7112).
    var largeTextLines: Int?

    var body: some View {
        if let text = status.words {
            Label {
                Text(text)
                    .lineLimit(singleLine || !dynamicTypeSize.isAccessibilitySize ? 1 : largeTextLines)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: status.attentionCount > 0 ? "exclamationmark.circle" : "clock")
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.orange)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(status.voiceOverWords ?? text)
            .accessibilityIdentifier("playback.marginTranscriptionStatus")
        }
    }
}
