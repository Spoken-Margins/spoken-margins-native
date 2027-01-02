import SwiftUI
import SessionKit
import UIKit

/// The card for a friend's Margin (or a review of new Margins) that sits in a fixed slot above the title on the Now
/// screen (#3220). It is pinned in a safe-area inset, not a child of the scroll view, so it never scrolls away. Every
/// stage has the same three parts (headline, a line of explanation, its buttons), and the card is as tall as its words:
/// no blank row (#3597). The buttons take the flattest rows that keep every title whole (#5707). The words and the
/// buttons are `PinnedMarginCard`; this only draws them.
struct PinnedMarginCardView: View {
    /// Where this copy draws (#6653 audit). The slot above the title takes the cards that hold the slot; a card that comes
    /// and goes by itself as play moves on (`Subject.floatsOverPane`, a link note's) floats over the pane's top instead, so
    /// it moves no button. On an item that keeps no room for a friend's card the slot's cards float too, above Next
    /// Margin's place (`spot`, #7112). The player puts one copy in each place; each draws only its own cards.
    enum Placement { case slot, floating, spot }

    @EnvironmentObject private var model: Gate1AppModel
    var placement: Placement = .slot
    /// False where this copy only says its cards to VoiceOver: the slot's copy is always mounted, and draws only on an
    /// item with room for it (#7112).
    var draws = true
    /// The follow offer has the last-Margin card's place (#7112).
    var followHoldsLastMargin = false
    /// The first half second after a card arrives or changes (`ArrivalTapGuard`).
    @State private var ownTapClock = ArrivalTapClock()
    @Environment(\.cardTapClock) private var placeTapClock
    private var tapClock: ArrivalTapClock { placeTapClock ?? ownTapClock }
    @State private var playbackTick = 0 // bumped by each progress tick: the countdown follows the playhead (#2074)
    @State private var caughtUpShare: PlainTextShare? // "Let Cole know" on the caught-up card (#4785)
    /// Says a line to VoiceOver. A test's own, so it can show the first card is announced (#6255).
    var announce: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

    private var moment: MarginMomentSequence? { model.marginMoment }
    private var isReview: Bool { moment?.isReview == true }

    /// Nothing while the slot is free: the card exists for the whole of a friend's listen, and only then.
    var body: some View {
        let _ = playbackTick
        // A 0-spacing stack, not a `Group`: it is there while the slot is free, so the first card's VoiceOver line below is
        // said. A `Group`'s watchers go to its children, and with no card it has none (#6255). The stack around this one
        // has 0 spacing too, so an empty slot still takes no room.
        VStack(spacing: 0) {
            // The voice's own clock runs while the episode is paused, so no playback tick moves this: refresh twice a second.
            if drawnCard != nil {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    if let card = drawnCard { content(card) }
                }
                .followsPlaybackClock(model.playbackClock, tick: $playbackTick) // only while a card is up, as before
            }
        }
        // Sending or cancelling leaves the caught-up card up; only Dismiss or moving on puts it away (#4785).
        .trackedSheet(item: $caughtUpShare) { PlainTextShareSheet(text: $0.text) }
        // A Margin that waits for a tap, or could not play, appears at the top of Now while VoiceOver's focus is elsewhere:
        // say so once, when the card enters that stage or another Margin replaces it (#3728). `VoiceOverAnnouncements`
        // decides; the stages that play aloud, and a guided Margin's 420 ms beat, stay silent. The key carries the Margin's
        // id because two single-Margin packets from one sender make equal cards, and `onChange` ignores equal values.
        .onChange(of: announcementKey) { previous, key in sayEntering(from: previous, to: key) }
        .onChange(of: floatingAnnouncementKey) { previous, key in sayEntering(from: previous, to: key) }
    }

    private var drawnCard: PinnedMarginCard? {
        guard draws else { return nil }
        guard placement != .floating else { return model.floatingMarginCard }
        guard let card = model.pinnedMarginCard, !(followHoldsLastMargin && card.isLastMargin) else { return nil }
        // Floating, a friend's card with no button would cover the page with no way to put it away (#7112, A12).
        return placement == .spot && !card.mayFloat ? nil : card
    }

    /// Said once, by the slot's copy, which is mounted on every pane, wherever the card draws.
    private func sayEntering(from previous: VoiceOverAnnouncements.CardKey, to key: VoiceOverAnnouncements.CardKey) {
        guard placement == .slot else { return }
        let guided = model.pendingImportedCommentary.map(model.effectiveRevealMode) == .guided
        if let text = VoiceOverAnnouncements.marginCard(from: previous, to: key, playsByItself: guided) {
            announce(text)
        }
    }

    private var announcementKey: VoiceOverAnnouncements.CardKey {
        VoiceOverAnnouncements.CardKey(
            card: model.pinnedMarginCard,
            marginID: model.pendingImportedCommentary?.interjection.id ?? model.playingImportedCommentary?.interjection.id
                // A second landing on a Margin from the same sender is announced too (#4934). A floating card's landing has
                // its own key, so it never makes the slot's card be said again (#6849 audit).
                ?? model.shownSilentMarginLanding.flatMap { $0.subject.floatsOverPane ? nil : $0.marginId })
    }

    private var floatingAnnouncementKey: VoiceOverAnnouncements.CardKey {
        let card = model.floatingMarginCard
        return VoiceOverAnnouncements.CardKey(card: card, marginID: card == nil ? nil : model.shownSilentMarginLanding?.marginId)
    }

    private func content(_ card: PinnedMarginCard) -> some View {
        PinnedMarginCardBody(
            card: card, detail: detail(card), isReview: isReview, navigationLocked: model.recordingNavigationIsLocked,
            surround: placement == .floating ? .bar : .soft,
            perform: { job in
                tapClock.listenerPressed()
                perform(job)
            })
            .arrivalGuarded(key: TapKey(card: card, marginID: announcementKey.marginID), clock: tapClock)
            .modifier(RisesIn(applies: placement == .spot))
    }

    /// What makes the card's buttons different ones, or moves them: not a countdown or a voice clock ticking.
    private struct TapKey: Equatable {
        let stage: String
        let titles: [String]
        let marginID: String?

        init(card: PinnedMarginCard, marginID: String?) {
            stage = card.stage.kind
            titles = card.actions.map(\.title)
            self.marginID = marginID
        }
    }

    /// The one line under the headline: what is wrong with the Margin first (being placed, an approximate place), then
    /// what a reply answers, then what the stage means.
    private func detail(_ card: PinnedMarginCard) -> String {
        // A floating card is about its own note, never the friend's Margin or moment the slot is on.
        if card.subject.floatsOverPane { return card.detail }
        // An assistant's question says the question itself in every stage (#6345).
        if card.decision != nil { return card.detail }
        // A Margin waiting for a tap shows what it says, so the listener can choose. One that plays by itself after a beat
        // keeps the card's own line: it would change the card's height for 420 ms.
        if card.stage == .waitingForTap, let pending = model.pendingImportedCommentary,
           let said = PinnedMarginCard.waitingTranscript(
               pending.interjection.shownTranscript, playsByItself: model.effectiveRevealMode(pending) == .guided) {
            return said
        }
        guard model.playingImportedCommentary == nil, model.pendingImportedCommentary == nil else { return card.detail }
        // The length of the copy playing now, for the copy-length note (#4175).
        let listenerCopyMs = model.snapshot.itemId == model.selectedItem.id ? model.snapshot.currentPlaybackDurationMs : nil
        guard let moment else {
            // Ordinary playback counting down to a friend's Margin (J5 step 2): the card is about the next one ahead.
            let target = model.pinnedCardUpNextPrompt.map { prompt in
                PinnedMarginCardDetail.Target(
                    interjection: prompt.interjection, layer: prompt.layer, plan: prompt.plan, placingDescription: nil,
                    listenerCopyMs: listenerCopyMs, subject: card.subject)
            }
            return PinnedMarginCardDetail.line(for: card, moment: nil, target: target)
        }
        let current = moment.playing ?? moment.target
        // A podcast Margin that isn't playing yet says where it will play, in the same words as its row (#3789).
        let target = model.sharedMarginRows.first(where: { $0.id == current.marginId }).map { row in
            PinnedMarginCardDetail.Target(
                interjection: row.interjection, layer: row.layer, plan: row.placementPlan,
                placingDescription: row.placementStatus.positionDescription, listenerCopyMs: listenerCopyMs, subject: card.subject)
        }
        return PinnedMarginCardDetail.line(
            for: card,
            moment: .init(isPlayingMargin: moment.isPlayingMargin, caption: current.caption,
                          isApproximate: current.isApproximate || model.marginMomentPositionIsApproximate),
            target: target)
    }

    private func perform(_ job: PinnedMarginCard.Action.Job) {
        switch job {
        case .goToNextMargin: model.goToNextMargin()
        case .skipThisMargin: skip()
        case .retry: model.retryImportedCommentary()
        case .playMomentNow: model.playMarginMomentNow()
        case .keepListening, .stopReview, .stopPlayingMine: model.endMarginMoment()
        case .listen: model.listenToPendingImportedCommentary()
        case .dismiss: model.skipPendingImportedCommentary()
        case .dismissSilentMargin:
            if placement != .floating, model.decisionAnsweredCard != nil { model.dismissDecisionAnsweredCard() } else { model.dismissSilentMarginLanding() }
        case .nextStop: model.goToNextTrailStop()
        case .startEarlier: model.startMarginEarlier()
        case .letFriendKnow:
            if case .caughtUp(_, _, let text, _) = model.pinnedMarginCard?.stage { caughtUpShare = PlainTextShare(text: text) }
        case .dismissCaughtUp: model.noteCatchUp(.dismissed)
        case .changeMarginDestination: model.reopenMarginDestination()
        case .answer(let choice): model.answerDecisionOnCard(with: choice)
        case .undoAnswer: model.undoDecisionAnswer()
        }
    }

    private func skip() {
        if model.playingImportedCommentary != nil { model.returnToSourceFromImportedCommentary() } else { model.skipMarginMomentVoice() }
    }
}

/// The card's drawing, with everything it needs handed in, so a layout test can draw it at each stage and text size
/// without a `Gate1AppModel` (#3597, #1933).
struct PinnedMarginCardBody: View {
    let card: PinnedMarginCard
    let detail: String
    let isReview: Bool
    let navigationLocked: Bool
    /// What is opaque round the card: a bar the width of the pane, or, where the page shows beside it, only the card and
    /// 8 pt of soft edge (#7112).
    enum Surround { case bar, soft }
    var surround: Surround = .bar
    let perform: (PinnedMarginCard.Action.Job) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.playerSplitPane) private var onItsSide
    /// The player's tighter cap: 75% of the pane in the landscape split (#5490), the room above the dock upright (#5707).
    /// Nil outside the player.
    @Environment(\.pinnedCardCap) private var playerCap
    @Environment(\.pinnedCardFold) private var fold
    @Environment(\.measuresOnly) private var measuresOnly
    @AccessibilityFocusState private var focusedPart: Part?
    /// The headline row's whole height and the buttons' at this width and text size, from a hidden copy and the drawn
    /// buttons (`headlineStaysPut`).
    @State private var headlineHeight: CGFloat = 0
    @State private var buttonsHeight: CGFloat = 0
    /// The tallest the words have been in this stage, so a countdown losing a word doesn't lift the button (#7112, A4).
    @State private var keptWords = KeptWords(key: "", width: 0, height: 0)
    /// The stage, the Margin, the text and the room they are kept for: a height kept in a taller room would make words that
    /// fit this one scroll.
    private var keptWordsKey: String {
        "\(card.stage.kind)|\(card.subject)|\(card.position ?? "")|\(dynamicTypeSize)|\(onItsSide)|\(detail == card.detail)|\(Int(contentCap))"
    }

    /// The words' own size, from a hidden copy: told again when the stage changes and the height doesn't. With the width,
    /// because a narrow moment while the player opens wraps the words into a column, and that height was then kept for good:
    /// the card was drawn with a gap in it, and the item's room was measured so tall that the page hid (#7112).
    private struct KeptWords: Equatable, Sendable {
        let key: String
        let width: CGFloat
        let height: CGFloat

        /// The taller of the two while only the words changed; the new one once anything else has.
        func keeping(_ now: KeptWords) -> KeptWords {
            key == now.key && abs(width - now.width) < 0.5 && height > now.height ? self : now
        }
    }

    /// The parts VoiceOver or Switch Control can focus, so the tone-only card's timer waits while one has focus (#3720).
    fileprivate enum Part: Hashable {
        case headline, detail
        case button(PinnedMarginCard.Action.Job)
    }

    /// From `.xLarge` up the buttons always stack, each loud button on a row of its own (#1933), and the detail line is not
    /// capped at two lines.
    private var isLargeText: Bool { dynamicTypeSize >= .xLarge }

    /// Upright on an iPhone at the accessibility sizes the card's type stops at xxxLarge, as it does on its side at every
    /// size, and the card closes up (#6798, #7112 A7): at accessibility5 one button filled the card and no word showed.
    /// From the device and the text size only, never a measured height, so a card can't change size by itself. Not a
    /// link note's card, which has its own large-text layout.
    private var isTight: Bool {
        Self.isTight(textSize: dynamicTypeSize, onItsSide: onItsSide) && !card.subject.floatsOverPane
    }

    static func isTight(textSize: DynamicTypeSize, onItsSide: Bool) -> Bool {
        !onItsSide && textSize.isAccessibilitySize && UIDevice.current.userInterfaceIdiom == .phone
    }

    private var capsType: Bool { onItsSide || isTight }
    private var typeRange: PartialRangeThrough<DynamicTypeSize> { DynamicTypeSize.paneRange(onItsSide: capsType) }

    /// The card's padding round its words and buttons.
    static func innerPadding(textSize: DynamicTypeSize, onItsSide: Bool) -> CGFloat {
        isTight(textSize: textSize, onItsSide: onItsSide) ? 10 : 12
    }

    private var innerPadding: CGFloat { isTight ? 10 : 12 }
    private var spacing: CGFloat { isTight ? 6 : 8 }

    /// No picture leads the headline where its room is short: upright at the accessibility sizes, and on a resting card on
    /// its side at large text, which shares its row with the fold chevron (#6771). By stage, so it can't come and go.
    private var dropsPicture: Bool { isTight || (onItsSide && isLargeText && !card.stage.holdsThePane) }

    private var contentCap: CGFloat { min(Self.maxContentHeight, playerCap ?? Self.maxContentHeight) }

    /// The tallest the card's words and buttons may be, inside its padding: with the padding the card stays under half
    /// the 852 pt phone screen, so the title, the transport and the Auto-play switch keep their room below it. Only the
    /// accessibility sizes reach it: a long name at accessibility3 drew the card 920 pt tall, taller than the screen (#3597).
    static let maxContentHeight: CGFloat = 380

    var body: some View {
        PinnedCardHeightCap(maxHeight: measuresOnly ? nil : contentCap) {
            if card.subject.floatsOverPane && dynamicTypeSize.isAccessibilitySize {
                // A link note's card at these sizes: its heading and Dismiss filled the card and left the note no room
                // (#6917). It never folds, and on its side its words take the pane's type cap (#6917 Design, rule 7).
                LinkNoteLargeText(card: card, detail: detail, perform: perform, focusedPart: $focusedPart)
                    .dynamicTypeSize(typeRange)
            } else if let fold, fold.isFolded {
                foldedRow(fold)
                    .dynamicTypeSize(typeRange)
            } else if measuresOnly {
                // Its natural height at this width: nothing here fills a height it is offered or keeps an old one.
                wordsAndButtons
                    .fixedSize(horizontal: false, vertical: true)
                    .dynamicTypeSize(typeRange)
            } else if isQuestion && (dynamicTypeSize.isAccessibilitySize || (onItsSide && isLargeText)) {
                // At the largest sizes the choices alone can fill the card and leave the question no room, so the whole
                // card scrolls, question first (#6345, Test Desk on 90065dea).
                ViewThatFits(in: .vertical) {
                    wordsAndButtons
                    ScrollView { wordsAndButtons }
                        .scrollBounceBehavior(.basedOnSize)
                }
                .dynamicTypeSize(typeRange)
            } else if buttonsLeaveNoLine {
                ScrollView { wordsAndButtons }
                    .scrollBounceBehavior(.basedOnSize)
                    .id(card.stage.kind) // another stage starts at its headline
                    .dynamicTypeSize(typeRange)
            } else {
                openCard
            }
        }
        .padding(innerPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
        #if DEBUG
        // Where the card is drawn and what it was offered, for the layout tests (#5490, Test Desk on 0247c02).
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { if !measuresOnly { PlayerSplitRoomProbe.cardDrawn = $0 } }
        .onGeometryChange(for: String.self) { "card drawn \($0.frame(in: .global)), safe area \($0.safeAreaInsets)" } action: {
            if !measuresOnly { PlayerSplitRoomProbe.card = $0 + ", content cap \(contentCap)" }
        }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("marginCard")
        // After the identifier, so VoiceOver's frame for the card is the card's, not its soft edge's.
        .background { if surround == .soft { SoftCardBacking() } }
        // The headline's whole height and the words', measured from clear copies so they never depend on which variant is
        // drawn. Out here for the same reason: inside, a copy taller than the card made VoiceOver's frame as tall as itself.
        .background(alignment: .top) {
            if !measuresOnly {
                ZStack(alignment: .topLeading) {
                    headlineMeasure
                    wordsMeasure
                }
                .padding(.horizontal, innerPadding)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in FeedbackBannerHold.marginCard.setTouched(true) }
                .onEnded { _ in FeedbackBannerHold.marginCard.setTouched(false) }
        )
        .onChange(of: focusedPart) { _, part in FeedbackBannerHold.marginCard.setFocused(part != nil) }
        .onDisappear { if !measuresOnly { FeedbackBannerHold.marginCard.reset() } }
        .padding(.horizontal, isTight ? 16 : 22)
        .padding(.top, surround == .soft ? CGFloat(NowCardRoom.gapAbove) : 8)
        .padding(.bottom, CGFloat(NowCardRoom.gapAbovePill))
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .background(surround == .bar ? AppColors.listeningBackground : .clear)
    }

    private var wordsAndButtons: some View {
        VStack(alignment: .leading, spacing: spacing) {
            words
            buttons
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { buttonsHeight = $0 }
        }
    }

    /// `buttonsHeight` keeps the last stage's height where this one has no button row.
    private var drawsButtons: Bool {
        !card.buttonArrangements(atAccessibility3OrLarger: dynamicTypeSize >= .accessibility3).isEmpty
    }

    /// The buttons alone would leave no whole line of the headline in the card's room (a long
    /// name's stacked buttons under the tallest pill on an iPhone SE): the card then scrolls whole, headline first, instead
    /// of cutting that line (#6771).
    private var buttonsLeaveNoLine: Bool {
        guard drawsButtons, buttonsHeight > 0 else { return false }
        return lineHeight(.headline) + spacing + buttonsHeight > contentCap + 0.5
    }

    /// The stages whose detail line is a Margin's own words, which can be long.
    private var capsDetail: Bool {
        if case .silentHere = card.stage { return true }
        return card.stage == .waitingForTap
    }

    /// The whole card: its words, which scroll inside the cap, and its buttons, always whole.
    private var openCard: some View {
        VStack(alignment: .leading, spacing: spacing) {
            // On its side the card's words and buttons stop growing at xxxLarge: at accessibility5 "Skip to just
            // before Ben" broke mid-word and the buttons took the whole card, leaving the headline "Ne" (#5490 Design
            // amendment, 2026-12-21). Read outside, `isLargeText` still stacks the buttons.
            // The words scroll inside the card once they would push it past its cap; the buttons are always whole.
            // On its side at accessibility sizes the room goes to the buttons, then the headline, then the count and
            // detail, which scroll under a headline that stays put; the words are clipped to their own frame, so they
            // never draw behind a button (#5490 Design ruling, 2026-12-22).
            // The words that scroll come to rest on whole lines, with a chevron while more lies below (#6771, #6798), at
            // every size: at the default one a button cut the countdown's second line in half (#7112, desk on 831a5e4d).
            ViewThatFits(in: .vertical) {
                words
                    .frame(minHeight: keptWords.key == keptWordsKey ? keptWords.height : nil, alignment: .top)
                if headlineStaysPut {
                    VStack(alignment: .leading, spacing: spacing) {
                        headlineRow.fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                        LinkNoteScroll(line: lineHeight(detailStyle)) { lowerWords }
                            .id(card.stage.kind)
                    }
                } else {
                    LinkNoteScroll(line: lineHeight(.headline), under: .init(
                        height: headlineHeight, gap: spacing, line: lineHeight(detailStyle))) { words }
                        .id(card.stage.kind)
                }
            }
            buttons
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { buttonsHeight = $0 }
        }
        .dynamicTypeSize(typeRange)
    }

    private var wordsMeasure: some View {
        words
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .dynamicTypeSize(typeRange)
            .opacity(0) // not `.hidden()`, which measures short (`NowRoomCopy`)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onGeometryChange(for: KeptWords.self) { [key = keptWordsKey] in
                KeptWords(key: key, width: $0.size.width, height: $0.size.height)
            } action: { keptWords = keptWords.keeping($0) }
    }

    private var headlineMeasure: some View {
        headlineRow
            .fixedSize(horizontal: false, vertical: true)
            .dynamicTypeSize(typeRange)
            .opacity(0) // not `.hidden()`, which measures short (`NowRoomCopy`)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headlineHeight = $0 }
    }

    /// The headline stays put above the scrolling count and detail only while it and one whole detail line fit in the
    /// card's cap with the buttons under them (#6771). Where the headline alone is taller than that (the last-Margin card on an iPhone SE on its side,
    /// held to the room above the tall pill: Test Desk app tests on 9be627b), all the words scroll together from the
    /// top, the headline first (#5490 Design rulings, seventh amendment rule 3 and eighth amendment). Before it is
    /// measured, it stays put, as before.
    private var headlineStaysPut: Bool {
        guard headlineHeight > 0 else { return true }
        let buttonsRoom = drawsButtons && buttonsHeight > 0 ? buttonsHeight + spacing : 0
        return headlineHeight + spacing + lineHeight(detailStyle) + buttonsRoom <= contentCap + 0.5
    }

    private var detailStyle: UIFont.TextStyle { isQuestion ? .title3 : .footnote }

    /// One line's height in the card's own type, capped where the card caps it.
    private func lineHeight(_ style: UIFont.TextStyle) -> CGFloat {
        UIFont.preferredFont(forTextStyle: style, compatibleWith: cappedTraits).lineHeight
    }

    private var cappedTraits: UITraitCollection {
        let size = capsType ? min(dynamicTypeSize, .splitPaneTextCap) : dynamicTypeSize
        return UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
    }

    /// The folded card on its side: the headline on one line and the chevron that opens it again (#5490 Design ruling,
    /// sixth amendment). The buttons are one tap away; nothing is removed or renamed.
    private func foldedRow(_ fold: PinnedCardFold) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(isLinkNote ? AppColors.listeningEvergreen : Color.white)
                .accessibilityHidden(true)
            Text(card.headline)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityIdentifier(headlineIdentifier)
            Spacer(minLength: 8)
            foldButton(folds: false, fold)
        }
    }

    /// The fold or unfold chevron: a 44 pt hit area at the card's top trailing corner.
    /// `raised` draws the chevron that much higher in it, level with the headline's first line.
    private func foldButton(folds: Bool, _ fold: PinnedCardFold, raised: CGFloat = 0) -> some View {
        Button { fold.setFolded(folds) } label: {
            Image(systemName: folds ? "chevron.up" : "chevron.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .offset(y: -raised)
                .minimumTapTarget()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(folds ? "Show the text" : "Show the card")
        .accessibilityHint(folds ? "Folds this card to one line." : "")
        .accessibilityIdentifier(folds ? "marginCard.fold" : "marginCard.unfold")
    }

    /// On its side, at every text size, the count ("3 of 3") starts the detail line instead of sitting beside the
    /// headline, so the headline has the card's width less its icon: on an iPhone SE beside "3 of 3" it had 120 pt and
    /// took three lines (#5490 Design rulings of 2026-12-22, the first amendment and the fifth's addendum; the kept card's
    /// Change already moves the same way, #5554).
    /// Upright too where the type is capped (#6798).
    private var countUnderHeadline: Bool { capsType }

    private var isQuestion: Bool { card.decision?.question == detail }

    /// The headline, the position and the detail line.
    private var words: some View {
        VStack(alignment: .leading, spacing: spacing) {
            headlineRow
            lowerWords
        }
        // The written card turning into the kept card: the icon, the detail and Change cross-fade (#5554). Still under
        // Reduce Motion.
        .motionAnimation(.easeInOut(duration: 0.3), value: keptInApp)
    }

    /// The icon, the headline and, except on its side at accessibility sizes, the count or Change beside it.
    private var headlineRow: some View {
        // The fold chevron is beside the row, not on its baseline: there its 44 pt pushed the headline 9 pt down the card.
        HStack(alignment: .top, spacing: 8) {
            headlineLine
            if let fold, fold.offersFold { foldButton(folds: true, fold, raised: 22 - lineHeight(.headline) / 2) }
        }
    }

    /// Where the count is under it, the headline has the whole row: no spacer beside it (#6771).
    private var headlineLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !dropsPicture {
                Image(systemName: icon)
                    .foregroundStyle(isLinkNote ? AppColors.listeningEvergreen : Color.white)
                    .accessibilityHidden(true)
            }
            Text(card.headline)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .foregroundStyle(.white)
                // Wraps at every size: the one-line rule (#3597) shrank and then cut a long name (#5707). A long
                // name can add a line between stages; a cut one was worse.
                .fixedSize(horizontal: false, vertical: true)
                .numericTextTransition()
                .accessibilityFocused($focusedPart, equals: .headline)
                .accessibilityIdentifier(headlineIdentifier)
                .frame(maxWidth: countUnderHeadline ? .infinity : nil, alignment: .leading)
            if !countUnderHeadline { Spacer(minLength: 8) }
            // The kept card's Change sits where a position would (#5554 Design, Screen 4); under the detail at large sizes.
            if !isLargeText, let change = card.headlineAction { changeButton(change) }
            if !countUnderHeadline, let position = card.trailingPosition {
                Text(position)
                    .font(Self.positionFont)
                    .foregroundStyle(.white.opacity(0.85))
                    .accessibilityIdentifier(positionIdentifier)
            }
        }
    }

    private static let positionFont = Font.footnote.weight(.semibold)
    private var positionIdentifier: String { isReview ? "review.progress" : "marginCard.position" }

    /// The detail line, which the count starts on its side at accessibility sizes, and Change under it at large sizes.
    private var lowerWords: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The detail, and under an assistant's question its own status line, share one colour.
            VStack(alignment: .leading, spacing: 4) {
                detailLine
                    // An assistant's question is set in the serif title style, as the Design's board draws it (#6345).
                    .font(isQuestion ? .system(.title3, design: .serif).weight(.semibold) : .footnote)
                    // The transcript of a Margin waiting for a tap, or of a silent one the listener went to (#4934), is capped at every
                    // size, so Listen and Dismiss stay on the screen. An assistant's question is never capped: it is what the
                    // choices answer (#6345, audit 4 on b687538).
                    .lineLimit(card.decision != nil ? nil : capsDetail ? (isLargeText ? 4 : 2) : (isLargeText ? nil : 2))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                // Under an assistant's question, its own line: "✓ Answered: …" or "No default: …", so neither cuts the other.
                if let status = card.decisionStatus {
                    Text(status)
                        .font(.footnote.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .accessibilityIdentifier("marginCard.decision.status")
                }
            }
            .foregroundStyle(.white.opacity(0.85))
            if isLargeText, let change = card.headlineAction { changeButton(change) }
        }
    }

    /// "3 of 3 · It plays by itself…" on its side at accessibility sizes, else the detail alone. VoiceOver reads the count,
    /// then the plain words; the inline icon (`detailText`) is only a picture of the control the words name.
    @ViewBuilder private var detailLine: some View {
        if countUnderHeadline, let position = card.trailingPosition {
            (Text(position).font(Self.positionFont) + Text(" · ") + detailText)
                .accessibilityRepresentation {
                    VStack(alignment: .leading) {
                        Text(position).accessibilityIdentifier(positionIdentifier)
                        Text(detail)
                            .accessibilityFocused($focusedPart, equals: .detail)
                            .accessibilityIdentifier("marginCard.detail")
                    }
                }
        } else {
            detailText
                .accessibilityLabel(detail)
                .accessibilityFocused($focusedPart, equals: .detail)
                .accessibilityIdentifier("marginCard.detail")
        }
    }

    private var keptInApp: Bool {
        if case .savedHere(_, .keptInApp) = card.stage { return true }
        return false
    }

    /// "Change" on the kept card (#5554): a text button, below the headline in weight, with a 44 pt hit area.
    private func changeButton(_ action: PinnedMarginCard.Action) -> some View {
        Button { perform(action.job) } label: { Text(action.title).minimumTapTarget() }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(AppColors.listeningAccent)
            .transition(.opacity)
            .accessibilityLabel("Change where your Margins go")
            .accessibilityHint(action.hint)
            .accessibilityFocused($focusedPart, equals: .button(action.job))
            .accessibilityIdentifier(identifier(action.job))
    }

    /// The detail line. When the card's own words name a control that is drawn as an icon (the saved-answer card's
    /// "tap Share below"), the icon is drawn inline before that word, so the listener can match the sentence to the
    /// control. A detail the view replaced (a placement note, a transcript) is drawn as plain text. It is `Text`, not a
    /// view, so the icon scales with the text and the line limit still applies (#3905).
    private var detailText: Text {
        guard detail == card.detail, let parts = card.detailAroundSymbol else { return Text(detail) }
        // A no-break space after the icon keeps it on the line with the word it points at.
        return Text("\(parts.before)\(Image(systemName: "square.and.arrow.up"))\u{00A0}\(parts.after)")
    }

    private var isLinkNote: Bool {
        if case .linkNote = card.subject { return true }
        return false
    }

    private var icon: String {
        // A stop someone marked (#5475): sparkles for an AI's, a person for a person's, whatever the stage.
        if case .stop(_, let maker) = card.subject { return maker == .person ? "person.crop.circle" : "sparkles" }
        if case .linkNote = card.subject { return "diamond" } // a quote link's note (#6505): the bar's and the rows' shape
        return switch card.stage {
        case .speaking, .reading, .voicePaused, .loading: "waveform"
        case .failed: "exclamationmark.triangle"
        case .comingUp, .waitingForTap, .silentHere, .upNext: "text.bubble"
        case .savedHere(_, .keptInApp): "tray.full" // the In the app row's picture (#5554)
        case .answerSaved, .savedHere: "checkmark.circle"
        case .lastMargin, .caughtUp: "text.bubble"
        }
    }

    /// The identifiers a review's UI tests already look for, kept on the same words.
    private var headlineIdentifier: String {
        if case .caughtUp = card.stage { return "pinnedCard.caughtUp" }
        guard isReview else { return "marginCard.headline" }
        if case .comingUp = card.stage { return "review.comingUp" }
        if card.stage == .speaking || card.stage == .reading || card.stage == .voicePaused { return "review.playing" }
        return "marginCard.headline"
    }

    /// One button per job, in the first of `PinnedMarginCard.buttonArrangements` where every title fits whole on one line
    /// (#5707); from `.xLarge` up, the last, one to a row. A title wider than its row wraps inside its button, never cut.
    /// A stage with nowhere to go draws no row at all. At accessibility3 and above "Start a minute earlier" is left off,
    /// so the stacked card keeps within its height budget (#4171).
    @ViewBuilder
    private var buttons: some View {
        let arrangements = card.buttonArrangements(atAccessibility3OrLarger: dynamicTypeSize >= .accessibility3)
        if let stacked = arrangements.last {
            if isLargeText, capsType,
               let shared = card.sharedRowArrangement(atAccessibility3OrLarger: dynamicTypeSize >= .accessibility3) {
                // Dismiss beside Listen, which gives back a whole row (#6771): on one line, else with the main title on two
                // whole-word lines and no picture, else stacked.
                ViewThatFits(in: .horizontal) {
                    sharedRows(shared, onTwoLines: false)
                    sharedRows(shared, onTwoLines: true)
                    rows(stacked)
                }
            } else if isLargeText {
                rows(stacked)
            } else {
                // Each arrangement's ideal width is its titles on one line, so the first that fits is the first that draws
                // every title whole.
                ViewThatFits(in: .horizontal) {
                    ForEach(arrangements.indices, id: \.self) { rows(arrangements[$0]) }
                }
            }
        }
    }

    /// The first row's two or more buttons, then each other main button alone. Only the first row says whether they fit: a
    /// title alone on its row may wrap.
    private func sharedRows(_ arrangement: [[PinnedMarginCard.Action]], onTwoLines: Bool) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(arrangement.indices, id: \.self) { index in
                if index == 0 {
                    HStack(spacing: 8) {
                        ForEach(arrangement[index], id: \.job) { action in
                            button(action, fills: fills(action, in: arrangement[index]),
                                   twoLineWidth: onTwoLines && action.prominence != .quiet ? twoLineWidth(action.title) : nil)
                        }
                    }
                } else {
                    ForEach(arrangement[index], id: \.job) { button($0, fills: true) }
                        .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity)
                }
            }
        }
    }

    /// The narrowest width at which the title takes at most two lines, broken between words.
    private func twoLineWidth(_ title: String) -> CGFloat {
        let size = UIFont.preferredFont(forTextStyle: .body, compatibleWith: cappedTraits).pointSize
        let font = UIFont.systemFont(ofSize: size, weight: .semibold)
        func width(_ text: String) -> Double { Double((text as NSString).size(withAttributes: [.font: font]).width) }
        let words = title.split(whereSeparator: \.isWhitespace).map { width(String($0)) }
        // A point of slack: SwiftUI's own layout may round a line up.
        return CGFloat(TwoLineTitle.narrowestWidth(words: words, space: width(" "))).rounded(.up) + 1
    }

    private func rows(_ arrangement: [[PinnedMarginCard.Action]]) -> some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(arrangement.indices, id: \.self) { index in
                let row = arrangement[index]
                // A quiet button on a row of its own under the others is centred, like a "Not now" under a sheet's buttons.
                let centred = index > 0 && row.allSatisfy { $0.prominence == .quiet }
                HStack(spacing: 8) {
                    ForEach(row, id: \.job) { button($0, fills: fills($0, in: row)) }
                }
                .frame(maxWidth: centred ? .infinity : nil, alignment: .center)
            }
        }
    }

    /// The button that takes the rest of its row: the first non-quiet one that isn't Retry, or a non-quiet button alone on
    /// its row. Every other button sits at its own width, so an arrangement draws at the width `ViewThatFits` measured.
    private func fills(_ action: PinnedMarginCard.Action, in row: [PinnedMarginCard.Action]) -> Bool {
        guard action.prominence != .quiet else { return false }
        if row.count == 1 { return true }
        return row.first { $0.prominence != .quiet && $0.job != .retry }?.job == action.job
    }

    private func button(_ action: PinnedMarginCard.Action, fills: Bool, twoLineWidth: CGFloat? = nil) -> some View {
        // Held for a moment while a Margin is being recorded: dimmed by its style, not hidden.
        let held = action.job.followsNavigationLock && navigationLocked
        // The identifier goes on the button itself, not on a container around the switch (#2898).
        return styledButton(action, fills: fills, twoLineWidth: twoLineWidth)
            // A long press shows the title full size only where the card's words stop growing (`capsType`); elsewhere the
            // title is already full size (audit on 6bb4580).
            .modifier(SplitCardButtonLargeContent(on: capsType, title: action.title, symbol: Self.symbol(action.job)))
            // On the button, not its label, so the row lays the hugging buttons out first.
            .layoutPriority(fills ? 0 : 1)
            .disabled(held)
            .accessibilityFocused($focusedPart, equals: .button(action.job))
            .accessibilityHint(action.hint)
            .accessibilityIdentifier(identifier(action.job))
    }

    /// The arrival preview's two looks (#5707): lime for the main button, dark with a hairline for the others.
    @ViewBuilder
    private func styledButton(_ action: PinnedMarginCard.Action, fills: Bool, twoLineWidth: CGFloat?) -> some View {
        switch action.prominence {
        case .primary:
            Button { perform(action.job) } label: { label(action, fills: fills, twoLineWidth: twoLineWidth) }
                .buttonStyle(ListeningPrimaryButtonStyle())
        case .secondary:
            Button { perform(action.job) } label: { label(action, fills: fills, twoLineWidth: twoLineWidth) }
                .buttonStyle(ListeningSecondaryButtonStyle())
        case .quiet:
            Button { perform(action.job) } label: { Text(action.title).multilineTextAlignment(.center).minimumTapTarget() }
                .font(Self.quietFont)
                .foregroundStyle(.white.opacity(0.85))
        }
    }

    static let quietFont = Font.subheadline.weight(.semibold)

    /// No line limit and no shrinking: a title wider than its button wraps, centred.
    @ViewBuilder
    private func label(_ action: PinnedMarginCard.Action, fills: Bool, twoLineWidth: CGFloat? = nil) -> some View {
        if let twoLineWidth {
            Text(action.title)
                .multilineTextAlignment(.center)
                .frame(minWidth: twoLineWidth, idealWidth: twoLineWidth, maxWidth: .infinity)
                .padding(.vertical, 4)
        } else {
            wholeLabel(action, fills: fills)
        }
    }

    private func wholeLabel(_ action: PinnedMarginCard.Action, fills: Bool) -> some View {
        Group {
            if case .answer = action.job {
                // A choice carries no tick, which would read as picked. The default is filled and has a dot (#6345 board).
                HStack(spacing: 6) {
                    if action.prominence == .primary {
                        Image(systemName: "circle.fill").font(.system(size: 8)).accessibilityHidden(true)
                    }
                    Text(action.title)
                }
            } else {
                Label(action.title, systemImage: Self.symbol(action.job))
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: fills ? .infinity : nil)
    }

    /// The identifiers the UI tests already look for, kept on the same jobs.
    private func identifier(_ job: PinnedMarginCard.Action.Job) -> String {
        switch job {
        case .goToNextMargin: "marginCard.next"
        case .skipThisMargin: "marginMoment.skip"
        case .retry: "importedCommentary.retry"
        case .playMomentNow: "marginMoment.playNow"
        case .keepListening, .stopReview, .stopPlayingMine: "marginMoment.end"
        case .listen: "importedCommentary.listen"
        case .dismiss: "importedCommentary.dismiss"
        case .dismissSilentMargin: "marginCard.silent.dismiss"
        case .nextStop: "stopCard.nextStop"
        case .startEarlier: "marginCard.startEarlier"
        case .letFriendKnow: "pinnedCard.letFriendKnow"
        case .dismissCaughtUp: "pinnedCard.dismissCaughtUp"
        case .changeMarginDestination: "marginCard.changeMarginDestination"
        case .answer: "marginCard.decision.choice"
        case .undoAnswer: "marginCard.decision.undo"
        }
    }

    static func symbol(_ job: PinnedMarginCard.Action.Job) -> String {
        switch job {
        case .goToNextMargin: "forward.end.alt.fill"
        case .skipThisMargin: "forward.end.fill"
        case .retry: "arrow.clockwise"
        case .playMomentNow, .listen: "play.fill"
        case .keepListening, .stopReview, .stopPlayingMine, .dismiss, .dismissSilentMargin, .dismissCaughtUp: "xmark"
        case .startEarlier: "gobackward.60"
        // A message, not Margins: the share arrow means only Share Margins on the player (#5601).
        case .letFriendKnow: "paperplane"
        case .changeMarginDestination: "tray.full"
        case .answer: "checkmark"
        case .undoAnswer: "arrow.uturn.backward"
        case .nextStop: "forward.end.fill"
        }
    }
}

/// The Large Content Viewer on a friend's card's button, only where the card's words stop at xxxLarge: on its side (#5490
/// Design ruling, call 2) and upright on an iPhone at the accessibility sizes (#6798).
private struct SplitCardButtonLargeContent: ViewModifier {
    let on: Bool
    let title: String
    let symbol: String

    func body(content: Content) -> some View {
        if on {
            content.accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
        } else {
            content
        }
    }
}

/// The link note card's words and ✕ at the accessibility sizes (#6917 Design): a one-line "Link note" label with ✕
/// beside it, the note at full width right under them, and the place ("About 31:05") after it. The note and the place
/// scroll in whole lines when they don't fit, so the first line shows without a scroll in the smallest card the player
/// draws. VoiceOver still reads the full headline, then the note, then Dismiss.
private struct LinkNoteLargeText: View {
    let card: PinnedMarginCard
    let detail: String
    let perform: (PinnedMarginCard.Action.Job) -> Void
    let focusedPart: AccessibilityFocusState<PinnedMarginCardBody.Part?>.Binding
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                label
                Spacer(minLength: 0)
                ForEach(card.actions.filter { $0.job == .dismissSilentMargin }, id: \.job) { dismiss($0) }
            }
            .frame(minHeight: 44)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
            ViewThatFits(in: .vertical) {
                words
                LinkNoteScroll(line: lineHeight) { words }
                    .id(detail) // another note starts at its first line
            }
            .accessibilityElement(children: .contain)
            .accessibilitySortPriority(2)
        }
    }

    private var label: some View {
        HStack(spacing: 10) {
            Image(systemName: "diamond").accessibilityHidden(true)
            Text(QuoteLinkNotes.name)
                .lineLimit(1)
                .accessibilityLabel(card.headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused(focusedPart, equals: .headline)
                .accessibilityIdentifier("marginCard.headline")
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(AppColors.listeningEvergreen)
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
        .accessibilitySortPriority(3)
    }

    private func dismiss(_ action: PinnedMarginCard.Action) -> some View {
        Button { perform(action.job) } label: {
            Image(systemName: "xmark")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.12), in: Circle())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.title)
        .accessibilityHint(action.hint)
        .accessibilityFocused(focusedPart, equals: .button(action.job))
        .accessibilityIdentifier("marginCard.silent.dismiss")
        .accessibilitySortPriority(1)
        .accessibilityShowsLargeContentViewer { Label(action.title, systemImage: "xmark") }
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(detail)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityFocused(focusedPart, equals: .detail)
                .accessibilityIdentifier("marginCard.detail")
            if let placeLine {
                Text(placeLine)
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true) // the headline already says the place
            }
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var placeLine: String? {
        guard case .linkNote(let atMs) = card.subject, case .silentHere(_, let isApproximate) = card.stage else { return nil }
        return QuoteLinkNotes.placeLine(timeMs: atMs, heard: !isApproximate)
    }

    private var lineHeight: CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        return UIFont.preferredFont(forTextStyle: .footnote, compatibleWith: traits).lineHeight
    }
}

/// The note's words when they don't fit: as many whole lines as there is room for, coming to rest on a whole line, with
/// a small chevron on the card's bottom edge while more lies below.
struct LinkNoteScroll<Words: View>: View {
    let line: CGFloat
    /// Set where the words start with a headline in larger type, whose lines are `line` tall.
    var under: LinesUnderHeadline?
    @ViewBuilder let words: () -> Words
    @State private var moreBelow = true // only drawn when the words overflow

    var body: some View {
        WholeLinesHeight(line: line, under: under) {
            ScrollView { words() }
                .scrollBounceBehavior(.basedOnSize)
                .scrollTargetBehavior(WholeLineScrollTarget(line: line, under: under))
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.containerSize.height < geometry.contentSize.height - 1
                } action: { _, more in
                    moreBelow = more
                    #if DEBUG
                    PlayerSplitRoomProbe.moreWordsBelow = more
                    #endif
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("marginCard.noteScroll")
        }
        .overlay(alignment: .bottom) {
            // 9 pt tall, 6 pt above the card's bottom edge, which is 12 pt under these words.
            Image(systemName: "chevron.compact.down")
                .resizable()
                .frame(width: 30, height: 9)
                .foregroundStyle(.white)
                .offset(y: 6)
                .opacity(moreBelow ? 1 : 0)
                .motionAnimation(.easeInOut(duration: 0.2), value: moreBelow)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// A headline's own height and the smaller lines under it, for a scroll that holds both.
struct LinesUnderHeadline {
    let height: CGFloat
    let gap: CGFloat
    let line: CGFloat
}

/// Gives its scroll view a whole number of lines of the room offered (`ScrollLines.height`), with up to 8 pt of what is
/// left over under the last line, so the chevron clears the letters that hang below it.
private struct WholeLinesHeight: Layout {
    let line: CGFloat
    let under: LinesUnderHeadline?

    private func wholeLines(in room: CGFloat) -> CGFloat {
        guard let under else { return CGFloat(ScrollLines.height(room: Double(room), line: Double(line))) }
        return CGFloat(ScrollLines.height(
            room: Double(room), head: Double(under.height), headLine: Double(line), gap: Double(under.gap), line: Double(under.line)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let natural = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        guard let room = proposal.height, room.isFinite, natural.height > room else { return natural }
        let lines = wholeLines(in: room)
        return CGSize(width: natural.width, height: lines + min(8, max(0, room - lines)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let natural = content.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let height = natural.height <= bounds.height
            ? bounds.height : wholeLines(in: bounds.height)
        content.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: height))
    }
}

private struct WholeLineScrollTarget: ScrollTargetBehavior {
    let line: CGFloat
    let under: LinesUnderHeadline?

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let viewport = Double(context.containerSize.height), offset = Double(target.rect.origin.y)
        let end = Double(context.contentSize.height) - viewport
        target.rect.origin.y = CGFloat(
            under.map {
                ScrollLines.rest(offset: offset, viewport: viewport, head: Double($0.height), headLine: Double(line),
                                 gap: Double($0.gap), line: Double($0.line), end: end)
            } ?? ScrollLines.rest(offset: offset, line: Double(line), end: end))
    }
}
