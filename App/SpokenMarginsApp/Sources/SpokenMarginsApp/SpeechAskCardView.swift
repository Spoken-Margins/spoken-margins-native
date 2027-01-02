import SwiftUI
import SessionKit

/// #4715 / #5016: the one line the app says before iOS asks about Speech Recognition. It sits in the Now pane's pinned
/// slot and shows only while `SpeechAskController` says the card is due and nothing else holds the slot (a friend's Margin
/// card or a footnote card keeps the slot first). The decisions are `SpeechRecognitionAsk`; this only draws them.
///
/// #5966: while the guided start is ending (a first Margin saved and the guide still running, then "Guided start done"),
/// the card waits, so the two never share the screen. Hear it land's end makes the card due before the store read that
/// marks the Margin heard ends the guide, so waiting on the done line alone let the card flash first. The guide is
/// observed here because Now Playing's tests host this slot without one.
struct SpeechAskCardSlot: View {
    @Environment(\.firstRunGuide) private var firstRunGuide

    var body: some View {
        if let firstRunGuide {
            GuidedSpeechAskCardSlot(guide: firstRunGuide)
        } else {
            SpeechAskCardSlotContent(guidedStartEnding: false)
        }
    }
}

private struct GuidedSpeechAskCardSlot: View {
    @ObservedObject var guide: FirstRunGuideModel
    @EnvironmentObject private var model: Gate1AppModel

    var body: some View {
        // A spoken save during the guide always ends it: heard back (the done line) or quietly (`promptDismissed`).
        let ending = guide.showsDoneLine
            || (guide.guide.showsOnNowPlaying && model.isOnboardingStepComplete(.firstInterjection))
        SpeechAskCardSlotContent(guidedStartEnding: ending)
    }
}

private struct SpeechAskCardSlotContent: View {
    let guidedStartEnding: Bool
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var controller = SpeechAskController.shared
    @State private var playbackTick = 0 // bumped by each progress tick: `slotIsFree` reads the pinned card, which follows the playhead (#2074)

    var body: some View {
        let _ = playbackTick
        Group {
            if controller.isCardShowing(slotIsFree: slotIsFree) {
                // Laid out like the friend's-card and footnote slots: the card's own fill is see-through, so an opaque
                // backing under it keeps the passage from scrolling through its words (#5016).
                SpeechAskCard(controller: controller, gutter: 0)
                    .cardOverPage(cornerRadius: 12)
                    .guardedOnArrival()
            }
        }
        .followsPlaybackClock(model.playbackClock, tick: $playbackTick)
    }

    /// One slot rule: a friend's Margin card, a footnote card, a locked recording and the guide's done line all keep the slot.
    private var slotIsFree: Bool {
        NowPinnedSlot(
            friendsMarginCardShowing: model.marginCardHoldsSlot,
            footnoteCardShowing: model.footnoteCard != nil,
            recordingIsLocked: model.recordingNavigationIsLocked,
            guidedStartEnding: guidedStartEnding,
            draftChangesCardShowing: model.draftChanges != nil
        ).isFreeForSpeechAsk
    }
}

/// The Margins tab and a Margin's own screen show the same card at their top when a re-ask came from there (search, Get
/// Transcript).
struct SpeechAskCardInList: View {
    let surface: SpeechAskController.Surface
    @ObservedObject private var controller = SpeechAskController.shared

    var body: some View {
        if controller.isCardShowing(on: surface, slotIsFree: true) {
            SpeechAskCard(controller: controller, gutter: 0)
                .environment(\.pinnedCardCap, nil) // these lists scroll, so the card is as tall as its words
                // The card is white on the player's dark green; these screens are light, so it brings that green along.
                .background(AppColors.listeningBackground, in: RoundedRectangle(cornerRadius: 12))
                .padding(.bottom, 12)
        }
    }
}

struct SpeechAskCard: View {
    @ObservedObject var controller: SpeechAskController
    /// The side margin: the Now pane's slot has its own, the lists already have one.
    var gutter: CGFloat = 22
    @EnvironmentObject private var model: Gate1AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The words are SessionKit's choice (`SpeechRecognitionAsk.cardWording`): the Margins words, or the friend's-packet
    /// words for a listener who has never recorded (#4715).
    private var wording: SpeechRecognitionAsk.CardWording { controller.ask.cardWording }

    private var isLargeText: Bool { dynamicTypeSize >= .xLarge }

    /// The player's cap on a pinned card's words and buttons (`pinnedCardCap`): 75% of the pane in the landscape split,
    /// the room above the dock upright. Nil outside the player.
    @Environment(\.pinnedCardCap) private var playerCap

    /// The cap is for a card inside 12 pt of its own padding and 8 pt of the slot's, top and bottom
    /// (`PlayerSplitLayout.pinnedCardPadding`); this card has 16 pt of its own, so its content gets 8 pt less.
    private var contentCap: CGFloat? { playerCap.map { max($0 - 8, 0) } }

    /// In the player the card's room is short, so from `.xLarge` up its buttons share a row and no picture
    /// leads the words: stacked, they left the question only the tops of its letters on an iPhone SE (#7247, #7112).
    private var isInPlayer: Bool { playerCap != nil }
    @State private var questionHeight: CGFloat = 0
    /// One line of a style, in the type the card is drawn in.
    private func lineHeight(_ style: UIFont.TextStyle) -> CGFloat {
        UIFont.preferredFont(
            forTextStyle: style,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))).lineHeight
    }

    var body: some View {
        // Like a friend's card (#5707): the words scroll inside the card once they would push it past the player's cap,
        // and Yes and Not now are always whole. With no cap the card had no limit, and on an iPhone on its side at
        // accessibility-large it filled the pane and pushed the player's controls off the screen (#6352).
        PinnedCardHeightCap(maxHeight: contentCap) {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .vertical) {
                    words
                    // Whole lines only, with a chevron while more lies below.
                    LinkNoteScroll(line: lineHeight(.headline), under: .init(
                        height: questionHeight, gap: 2, line: lineHeight(.subheadline))) { words }
                }
                buttons
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, gutter)
        // One announcement per ask, so VoiceOver's focus (which doesn't move) hears it, but not again when the slot frees up.
        .onAppear { if controller.shouldAnnounceCard() { AccessibilityNotification.Announcement(wording.headline).post() } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("speechAsk.card")
    }

    /// The icon, the headline and the detail line.
    private var words: some View {
        HStack(alignment: .top, spacing: 12) {
            if !(isInPlayer && isLargeText) {
                Image(systemName: "text.bubble")
                    .font(.title3)
                    .foregroundStyle(AppColors.listeningAccent)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(wording.headline).font(.headline)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { questionHeight = $0 }
                if let detail = wording.detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.85))
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// Yes and Not now: side by side, stacked from `.xLarge` up outside the player.
    private var buttons: some View {
        let row = isLargeText && !isInPlayer ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return row {
            Button { controller.yes(model: model) } label: {
                Text("Yes").frame(maxWidth: .infinity)
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityLabel(wording.yesAccessibilityLabel)
            .accessibilityIdentifier("speechAsk.yes")
            Button { controller.notNow() } label: {
                Text("Not now").fixedSize().minimumTapTarget()
            }
            .font(.subheadline.weight(.semibold))
            .layoutPriority(1) // beside Yes, which takes the rest of the row
            .foregroundStyle(.white.opacity(0.85))
            .accessibilityLabel("Not now")
            .accessibilityIdentifier("speechAsk.notNow")
        }
    }
}
