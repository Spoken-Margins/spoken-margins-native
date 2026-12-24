import SwiftUI
import SessionKit

/// The quote link's card in the Now tab's Nearby Margins slot (#6376, Design "Screens"): who the link says it's from,
/// the quote, one state line, the first note, the other notes' times, Keep and ✕. Drawn only for the item the card is
/// about. Its words and rules are `QuoteLinkCardState`; this only draws them.
struct QuoteLinkCardSlot: View {
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject var arrival: QuoteLinkArrival

    var body: some View {
        if let card = arrival.card, card.itemId == model.selectedItem.id {
            QuoteLinkCard(state: card.state, keep: { model.keepQuoteLinkNotes() }, dismiss: { model.dismissQuoteLinkCard() },
                          showMore: { arrival.showLinkNotes() })
                // Play before the quote was found: listening stops, the episode plays from the estimate (Default taken 5).
                .onChange(of: model.snapshot.status.isPlaybackActive) { _, playing in
                    if playing { arrival.playbackStarted(itemId: model.snapshot.itemId) }
                }
        }
    }
}

struct QuoteLinkCard: View {
    let state: QuoteLinkCardState
    let keep: () -> Void
    let dismiss: () -> Void
    /// The "More" line: the player's Margins tab opens at the first link note (#6505).
    var showMore: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 19 pt at the default size, scaled with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var quoteSize: CGFloat = 19
    @ScaledMetric(relativeTo: .subheadline) private var stateSize: CGFloat = 15

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            topRow
            if let quote = state.shownQuote {
                HStack(alignment: .top, spacing: 12) {
                    Rectangle()
                        .fill(AppColors.listeningEvergreen)
                        .frame(width: 3)
                    // Never truncated: the card grows with the text, at every size through AX5.
                    Text(verbatim: quote)
                        .font(.system(size: quoteSize, design: .serif).italic())
                        .fixedSize(horizontal: false, vertical: true)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let note = state.note {
                // Plain text: a web address in a note is shown, never a link.
                Text(verbatim: note)
                    .font(state.shownQuote == nil ? .body : .subheadline)
                    .foregroundStyle(state.shownQuote == nil ? Color.white : AppColors.watchSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            statusLine
            if let more = state.moreLine(compact: dynamicTypeSize.isAccessibilitySize) {
                Divider().overlay(Color.white.opacity(0.2))
                // Tappable (#6505): the notes list in the Margins tab as "Link note" rows, before and after Keep.
                Button(action: showMore) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Label {
                            Text(verbatim: more)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "diamond")
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(AppColors.listeningEvergreen)
                .accessibilityHint("Opens the Margins tab at the link notes")
                .accessibilityIdentifier("quoteLink.more")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 18))
        .foregroundStyle(.white)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quoteLink.card")
    }

    private var topRow: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(verbatim: state.eyebrow.uppercased())
                .font(.footnote.weight(.semibold))
                .tracking(1)
                .foregroundStyle(AppColors.listeningEvergreen)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(state.accessibilityLabel)
            Spacer(minLength: 8)
            switch state.keep {
            case .hidden:
                EmptyView()
            case .keep:
                Button(action: keep) {
                    Text("Keep")
                        .font(.system(size: stateSize, weight: .semibold))
                        .foregroundStyle(AppColors.evergreen)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 36)
                        .background(AppColors.softGreen, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Keep the link's notes on this episode")
                .accessibilityIdentifier("quoteLink.keep")
            case .kept:
                Text("Kept")
                    .font(.system(size: stateSize, weight: .semibold))
                    .foregroundStyle(AppColors.watchSecondary)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("quoteLink.kept")
            }
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.12), in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss the link's notes")
            .accessibilityIdentifier("quoteLink.dismiss")
        }
    }

    private var statusLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            statusGlyph
            Text(verbatim: state.statusText)
                .font(.system(size: stateSize, weight: isAboutHere ? .regular : .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("quoteLink.status")
        }
        // A reserved height so the card doesn't jump between states.
        .frame(minHeight: stateSize * 1.6, alignment: .leading)
        .accessibilityHidden(true) // read with the eyebrow's label
    }

    private var isAboutHere: Bool {
        if case .aboutHere = state.finding { return true }
        return false
    }

    /// The glyph carries the meaning by shape, never by colour alone.
    @ViewBuilder private var statusGlyph: some View {
        switch state.finding {
        case .finding:
            Image(systemName: "waveform")
                .foregroundStyle(AppColors.listeningEvergreen)
                .symbolEffect(.pulse, isActive: !reduceMotion)
        case .found:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(AppColors.listeningEvergreen)
        case .aboutHere:
            Image(systemName: "circle.dashed")
                .foregroundStyle(AppColors.watchSecondary)
        }
    }
}
