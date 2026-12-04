import SwiftUI
import SessionKit

// The row a paused or ended sender sees above "Send as a file" on Share Margins (#1728 Design, states A, B and C): a
// calendar tile with the day links come back, or a slashed link once they have ended, then one line saying so and one
// fixed reason. The tile never carries meaning by colour alone; the words say everything it shows.

#if SM_SHARE_LINK_CREATION

struct ShareLinkStandingRow: View {
    let standing: ShareLinkLinkStanding
    /// Drawn in scrolling content (the compact bars, #5411): reported as drawn only once scrolled into view.
    var inScrollingContent = false
    /// Called when the row is on screen: its second line says what the takedown line would, so that line counts as shown.
    var onDrawn: () -> Void = {}
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                // The tile above the words, so line 1 can wrap without leaving one word alone.
                VStack(alignment: .leading, spacing: 8) {
                    ShareLinkStandingTile(standing: standing)
                    words
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    ShareLinkStandingTile(standing: standing)
                    words
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ShareLinkStandingWords.accessibilityLabel(standing) ?? "")
        .accessibilityIdentifier("build23.sender.share.link.standing")
        .modifier(ShareLinkDrawnWhenSeen(inScrollingContent: inScrollingContent, onSeen: onDrawn))
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(ShareLinkStandingWords.title(standing) ?? "")
                .font(.headline)
                .foregroundStyle(AppColors.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(ShareLinkStandingWords.reason)
                .font(.footnote)
                .foregroundStyle(AppColors.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The 42 × 46 pt tile: the month over the day for a dated pause, a slashed link once links have ended, a pause symbol
/// when no date is known yet. Hidden from VoiceOver; the row's label reads the date in full.
private struct ShareLinkStandingTile: View {
    let standing: ShareLinkLinkStanding
    @ScaledMetric(relativeTo: .headline) private var width: CGFloat = 42
    @ScaledMetric(relativeTo: .headline) private var height: CGFloat = 46
    @ScaledMetric(relativeTo: .caption2) private var monthSize: CGFloat = 10
    @ScaledMetric(relativeTo: .title3) private var daySize: CGFloat = 20
    @ScaledMetric(relativeTo: .title3) private var symbolSize: CGFloat = 20

    var body: some View {
        content
            .frame(width: width, height: height)
            .background(AppColors.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppColors.border, lineWidth: 0.75))
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var content: some View {
        switch standing {
        case .paused(let until?):
            let tile = ShareLinkStandingWords.tile(until)
            VStack(spacing: 0) {
                Text(tile.month)
                    .font(.system(size: monthSize, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(AppColors.ochreText)
                Text(tile.day)
                    .font(.system(size: daySize, weight: .semibold))
                    .foregroundStyle(AppColors.text)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        case .ended:
            // SF Symbols has no slashed link: a 2 pt bar across it at 45°.
            Image(systemName: "link")
                .font(.system(size: symbolSize))
                .foregroundStyle(AppColors.secondaryText)
                .overlay {
                    Capsule()
                        .fill(AppColors.secondaryText)
                        .frame(width: 2, height: symbolSize * 1.3)
                        .rotationEffect(.degrees(45))
                }
        case .paused(nil), .open:
            Image(systemName: "pause.fill")
                .font(.system(size: symbolSize * 0.8))
                .foregroundStyle(AppColors.secondaryText)
        }
    }
}

#endif
