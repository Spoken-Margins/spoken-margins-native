import SwiftUI
import SessionKit

/// Local list filtering, using the playback switch's existing button treatment. Always one row (#5623, #5775): at
/// accessibility sizes the chips stacked into three 44 pt rows and took half a landscape pane, so no whole Margin showed.
/// Their words stop growing at `textCap`, the Next Margin pill's own cap, and shrink to 75% before they would truncate,
/// so "✓ Shared" fits an upright iPhone SE; a long press shows a chip's words full size (the Large Content Viewer).
struct PlaybackMarginsFilterView: View {
    static let textCap = NextMarginPillFrame.textCap
    @Binding var selection: PlaybackMarginsList.Filter

    var body: some View {
        HStack(spacing: 4) {
            ForEach(PlaybackMarginsList.Filter.allCases, id: \.self) { option in
                Button { selection = option } label: {
                    // Selected is told by a checkmark as well as an opaque pill, the same one the pane switch draws (#1923, #3735).
                    HStack(spacing: 4) {
                        if selection == option {
                            Image(systemName: "checkmark").font(.caption.weight(.bold))
                        }
                        Text(option.title)
                    }
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .dynamicTypeSize(...Self.textCap)
                    // Room around the words, so a chip never hugs them even when laid out at its ideal width (#5773).
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(selection == option ? Color.playbackSegment(PlaybackSegmentPalette.fill, alpha: PlaybackSegmentPalette.filterSelectedFillAlpha) : .clear,
                                in: RoundedRectangle(cornerRadius: 10))
                    // A clear chip has nothing to hit-test but its text, so the unselected chips were as small as
                    // their words. The shape gives every chip its whole 44 pt frame to tap (#2900).
                    .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.playbackSegment(selection == option ? PlaybackSegmentPalette.selectedLabel : PlaybackSegmentPalette.unselectedLabel))
                .accessibilityLabel(option.title)
                .accessibilityShowsLargeContentViewer { Text(option.title) }
                .accessibilityIdentifier("playback.margins.filter.\(option.rawValue)")
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Color.playbackSegment(PlaybackSegmentPalette.fill, alpha: PlaybackSegmentPalette.trayAlpha), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filter Margins")
        .accessibilityIdentifier("playback.margins.filter")
    }
}
