import SessionKit
import SwiftUI

// The two places a card can stand on Now (#7112): the room an item with a friend's Margins keeps at the top of the page,
// and, on any other item, the spot above Next Margin's place. In both, a card arriving, changing or leaving moves nothing.

/// The top slot. It takes the item's room whatever card is drawn, and draws the card over that room and, where the card is
/// taller, over the page under it. Its three children, in order: the open and the folded card the room is measured from,
/// which are never drawn, and the cards.
struct NowCardSlotLayout: Layout {
    let keepsRoom: Bool
    /// The page shows under an open card, so the room is the open countdown card's; else the folded card's.
    let pageShows: Bool
    /// From the slot's top to the tallest pill, once measured.
    let roomAbovePill: CGFloat?
    /// The tallest the drawn cards may be, their padding included.
    let cap: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        guard keepsRoom, subviews.count == 3 else { return CGSize(width: width, height: 0) }
        let copy = subviews[pageShows ? 0 : 1].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: width, height: Self.room(copyHeight: copy.height, roomAbovePill: roomAbovePill))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, view) in subviews.enumerated() {
            view.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: index == 2 ? cap : nil))
        }
    }

    /// The room for a measuring copy `copyHeight` tall, which has the drawn card's own gaps round it.
    static func room(copyHeight: CGFloat, roomAbovePill: CGFloat?) -> CGFloat {
        CGFloat(NowCardRoom.height(
            card: Double(copyHeight) - NowCardRoom.gapAbove - NowCardRoom.gapAbovePill, roomAbovePill: roomAbovePill.map(Double.init)))
    }
}

struct TempCopies: View {
    let card: PinnedMarginCard?
    let place: String
    private func raw(_ card: PinnedMarginCard, only: Bool) -> some View {
        PinnedMarginCardBody(card: card, detail: card.detail, isReview: false, navigationLocked: false, surround: .soft) { _ in }
            .environment(\.pinnedCardCap, nil)
            .environment(\.pinnedCardFold, PinnedCardFold(offersFold: false, isFolded: false) { _ in })
            .environment(\.measuresOnly, only)
    }
    private func told<V: View>(_ name: String, _ view: V) -> some View {
        view.fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self) { [place] in print("VARIANT \(place) \(name) \($0.size)"); return $0.size } action: { _ in }
    }
    var body: some View {
        if let card {
            VStack(spacing: 0) {
                told("A roomcopy", NowRoomCopy(card: card, folded: false))
                told("B only+opacity", raw(card, only: true).opacity(0))
                told("C old+opacity", raw(card, only: false).opacity(0))
                told("D old+hidden", raw(card, only: false).hidden())
                told("E only+opacity+anyview", AnyView(raw(card, only: true)).opacity(0))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { print("VARIANT \(place) CARD \(card)") }
        }
    }
}

/// One of the copies the room is measured from: the countdown card at its longest, open or folded. Laid out, never drawn,
/// heard or tapped.
struct NowRoomCopy: View {
    let card: PinnedMarginCard?
    let folded: Bool

    var body: some View {
        ZStack {
            if let card {
                PinnedMarginCardBody(card: card, detail: card.detail, isReview: false, navigationLocked: false, surround: .soft) { _ in }
                    .environment(\.pinnedCardCap, nil)
                    .environment(\.pinnedCardFold, PinnedCardFold(offersFold: false, isFolded: folded) { _ in })
                    .environment(\.measuresOnly, true)
            }
        }
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension NowRoomCopy {
    /// Tells the room this copy asks for: 0 with no card, and while the pane is still opening and too narrow for one.
    func onRoomChange(_ action: @escaping (CGFloat) -> Void) -> some View {
        onGeometryChange(for: CGFloat.self) { copy in
            print("COPY room copy \(copy.size)")
            guard copy.size.height > 0.5, copy.size.width >= Self.narrowestPane else { return 0 }
            return NowCardSlotLayout.room(copyHeight: copy.size.height, roomAbovePill: nil)
        } action: { action($0) }
    }

    /// Narrower than any pane a card is drawn in: an iPhone SE on its side gives it about 320 pt.
    private nonisolated static let narrowestPane: CGFloat = 200
}

extension EnvironmentValues {
    /// This card is a copy that only takes measurements: it reports nothing to the rest of the app.
    @Entry var measuresOnly = false
    /// The clock of the place a card is drawn in; nil for a card on its own, which keeps one itself.
    @Entry var cardTapClock: ArrivalTapClock?
}

extension Gate1AppModel {
    /// What stands in line for the card's place on Now, first come `NowPinnedSlot`'s cards. On an item with no room for a
    /// friend's card, one with no button isn't drawn (`mayFloat`), so it holds nothing back.
    func nowCardQueue(follow: ArrivalFollowOffer, keepsRoom: Bool) -> NowCardQueue {
        let card = pinnedMarginCard.flatMap { $0.subject.floatsOverPane ? nil : $0 }
        let drawn = card.flatMap { keepsRoom || $0.mayFloat ? $0 : nil }
        return NowCardQueue(
            marginCard: drawn.map { $0.isLastMargin ? .lastMargin : .other } ?? .none,
            footnoteCardShowing: footnoteCard != nil,
            draftChangesCardShowing: draftChanges.map { $0.run.itemId == snapshot.itemId } ?? false,
            speechAskShowing: SpeechAskController.shared.isCardShowing(slotIsFree: card == nil),
            followOfferShowing: follow.isShowing,
            firstMarginPromptShowing: isFirstMarginPromptShowing,
            recordingIsLocked: recordingNavigationIsLocked)
    }

    /// The countdown card the item's room is measured from (`NowCardRoom.measuringCard`), nil with no friend's Margins.
    var nowRoomCard: PinnedMarginCard? {
        guard hasEnabledImportedCommentary else { return nil }
        let prompts = importedCommentaryPrompts(includeAnnounced: true)
        var arrivals: Set<NowCardRoom.Arrival> = [.playsByItself, .toneThenTap]
        if prompts.contains(where: { $0.layer.revealMode == .fresh }) { arrivals.insert(.waitsForYou) }
        return NowCardRoom.measuringCard(
            names: prompts.map { $0.senderLabel }, count: prompts.count, noun: sourceNoun,
            isMedia: selectedItem.isNativeAudio, arrivals: arrivals)
    }
}

/// The cards of one place, one at a time in `NowPinnedSlot`'s order, then the follow offer. The top slot's copy is mounted
/// on every item, since the friend's card's announcements come from it, and draws only where the item keeps the room.
struct NowPlaceCards: View {
    let place: PinnedMarginCardView.Placement
    let draws: Bool
    @ObservedObject var follow: ArrivalFollowOffer
    @EnvironmentObject private var model: Gate1AppModel
    @ObservedObject private var speechAsk = SpeechAskController.shared
    @State private var playbackTick = 0 // the friend's card the follow offer waits for comes and goes with the playhead (#2074)

    var body: some View {
        let _ = playbackTick
        let queue = follow.isShowing ? model.nowCardQueue(follow: follow, keepsRoom: place == .slot) : NowCardQueue()
        VStack(spacing: 0) {
            PinnedMarginCardView(placement: place, draws: draws, followHoldsLastMargin: queue.followReplacesLastMargin)
            if draws {
                // A note read where it is cited: the same place, never beside a friend's card (#3777).
                FootnoteCardPinnedView()
                // "Hear what changed" (#6006): which change of how many, and the Margin that asked for it.
                DraftChangesCardView()
                // The app's line before iOS asks about Speech Recognition; a friend's card keeps the place first (#4715).
                SpeechAskCardSlot()
                if queue.isFreeForFollow { ArrivalFollowCard(follow: follow) }
            }
        }
        .followsPlaybackClock(model.playbackClock, tick: $playbackTick)
    }
}

/// The cards held to a cap as a whole (#6352): one that has no cap of its own, or whose buttons alone pass it, scrolls. The
/// scroll is there only while they overflow, so the Now pane stays the one scroll view a status-bar tap finds.
struct CappedCards<Cards: View>: View {
    let cap: CGFloat?
    @ViewBuilder let cards: () -> Cards
    /// One clock for both variants, so a press that makes the cards start to scroll is still known in the other one (#460).
    @State private var tapClock = ArrivalTapClock()

    var body: some View {
        PinnedSlotHeightCap(maxHeight: cap) {
            ViewThatFits(in: .vertical) {
                AnyView(cards())
                    #if DEBUG
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { PlayerSplitRoomProbe.slot = "slot plain at \($0)" }
                    #endif
                ScrollView { AnyView(cards()) } // behind its own `AnyView`, like the pane's other deep subtrees (#5993)
                    .scrollBounceBehavior(.basedOnSize)
                    #if DEBUG
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { PlayerSplitRoomProbe.slot = "slot SCROLLING at \($0)" }
                    #endif
            }
        }
        .environment(\.cardTapClock, tapClock)
    }
}

/// The spot above Next Margin's place: a card, the feedback tag, or one above the other in the order they came
/// (`FloatingSpotStack`). It stands on the place the tallest pill would take, shown or not, so its bottom edge never moves.
struct NowFloatingSpot<Card: View, Tag: View, Base: View>: View {
    let tagIsUp: Bool
    /// The card's own height as drawn, 0 with none, and the tag's.
    let cardHeightChanged: (CGFloat) -> Void
    let tagHeightChanged: (CGFloat) -> Void
    @ViewBuilder let card: () -> Card
    @ViewBuilder let tag: () -> Tag
    /// What the spot stands on: the pill's measuring copy, or nothing where no pill floats.
    @ViewBuilder let base: () -> Base
    @State private var stack = FloatingSpotStack()
    @State private var cardHeight: CGFloat = 0
    /// The lower one's last height, kept while the one above it is still up.
    @State private var keptHeight: CGFloat = 0

    var body: some View {
        FloatingSpotLayout(tagIsLower: stack.lower == .tag, keptHeight: stack.keepsLowerRoom ? keptHeight : 0) {
            VStack(spacing: 0) { card() }
                .shadow(radius: 8, y: 3)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    cardHeight = height
                    cardHeightChanged(height)
                    update(card: height > 0.5, tag: tagIsUp)
                    if height > 0.5, stack.lower == .card { keptHeight = height }
                }
            VStack(spacing: 0) { tag() }
                .shadow(radius: 8, y: 3)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    tagHeightChanged(height)
                    if height > 0.5, stack.lower == .tag { keptHeight = height }
                }
            VStack(spacing: 0) { base() }
        }
        .onChange(of: tagIsUp, initial: true) { _, up in update(card: cardHeight > 0.5, tag: up) }
    }

    private func update(card: Bool, tag: Bool) { stack.update(card: card, tag: tag) }
}

/// The card, the tag and what they stand on, bottom up.
private struct FloatingSpotLayout: Layout {
    let tagIsLower: Bool
    let keptHeight: CGFloat

    private func heights(_ subviews: Subviews, width: CGFloat?) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: heights(subviews, width: proposal.width).reduce(keptHeight, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let heights = heights(subviews, width: bounds.width)
        var bottom = bounds.maxY - heights[2]
        subviews[2].place(at: CGPoint(x: bounds.minX, y: bottom), proposal: ProposedViewSize(width: bounds.width, height: heights[2]))
        bottom -= keptHeight
        for index in tagIsLower ? [1, 0] : [0, 1] {
            bottom -= heights[index]
            subviews[index].place(at: CGPoint(x: bounds.minX, y: bottom), proposal: ProposedViewSize(width: bounds.width, height: heights[index]))
        }
    }
}
