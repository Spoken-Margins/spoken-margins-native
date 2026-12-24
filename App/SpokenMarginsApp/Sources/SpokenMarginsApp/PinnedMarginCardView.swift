import SwiftUI
import SessionKit

/// The card for a friend's Margin (or a review of new Margins) that sits in a fixed slot above the title on the Now
/// screen (#3220). It is pinned in a safe-area inset, not a child of the scroll view, so it never scrolls away. Every
/// stage has the same three parts (headline, a line of explanation, its buttons), and the card is as tall as its words:
/// no blank row (#3597). The buttons take the flattest rows that keep every title whole (#5707). The words and the
/// buttons are `PinnedMarginCard`; this only draws them.
struct PinnedMarginCardView: View {
    /// Where this copy draws (#6653 audit). The slot above the title takes the cards that hold the slot; a card that comes
    /// and goes by itself as play moves on (`Subject.floatsOverPane`, a link note's) floats over the pane's top instead, so
    /// it moves no button. The player puts one copy in each place; each draws only its own cards.
    enum Placement { case slot, floating }

    @EnvironmentObject private var model: Gate1AppModel
    var placement: Placement = .slot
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
        placement == .slot ? model.pinnedMarginCard : model.floatingMarginCard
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
            perform: perform)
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
            if placement == .slot, model.decisionAnsweredCard != nil { model.dismissDecisionAnsweredCard() } else { model.dismissSilentMarginLanding() }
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
    let perform: (PinnedMarginCard.Action.Job) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The player's tighter cap: 75% of the pane in the landscape split (#5490), the room above the dock upright (#5707).
    /// Nil outside the player.
    @Environment(\.pinnedCardCap) private var playerCap
    @AccessibilityFocusState private var focusedPart: Part?

    /// The parts VoiceOver or Switch Control can focus, so the tone-only card's timer waits while one has focus (#3720).
    private enum Part: Hashable {
        case headline, detail
        case button(PinnedMarginCard.Action.Job)
    }

    /// From `.xLarge` up the buttons always stack, each loud button on a row of its own (#1933), and the detail line is not
    /// capped at two lines.
    private var isLargeText: Bool { dynamicTypeSize >= .xLarge }

    /// The tallest the card's words and buttons may be, inside its padding: with the padding the card stays under half
    /// the 852 pt phone screen, so the title, the transport and the Auto-play switch keep their room below it. Only the
    /// accessibility sizes reach it: a long name at accessibility3 drew the card 920 pt tall, taller than the screen (#3597).
    static let maxContentHeight: CGFloat = 380

    var body: some View {
        PinnedCardHeightCap(maxHeight: min(Self.maxContentHeight, playerCap ?? Self.maxContentHeight)) {
            if isQuestion && dynamicTypeSize.isAccessibilitySize {
                // At the largest sizes the choices alone can fill the card and leave the question no room, so the whole
                // card scrolls, question first (#6345, Test Desk on 90065dea).
                ViewThatFits(in: .vertical) {
                    wordsAndButtons
                    ScrollView { wordsAndButtons }
                        .scrollBounceBehavior(.basedOnSize)
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    // The words scroll inside the card once they would push it past its cap; the buttons are always whole.
                    ViewThatFits(in: .vertical) {
                        words
                        ScrollView { words }
                            .scrollBounceBehavior(.basedOnSize)
                    }
                    buttons
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("marginCard")
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in FeedbackBannerHold.marginCard.setTouched(true) }
                .onEnded { _ in FeedbackBannerHold.marginCard.setTouched(false) }
        )
        .onChange(of: focusedPart) { _, part in FeedbackBannerHold.marginCard.setFocused(part != nil) }
        .onDisappear { FeedbackBannerHold.marginCard.reset() }
        .padding(.horizontal, 22)
        .padding(.vertical, 8)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .background(AppColors.listeningBackground)
    }

    private var wordsAndButtons: some View {
        VStack(alignment: .leading, spacing: 8) {
            words
            buttons.fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The stages whose detail line is a Margin's own words, which can be long.
    private var capsDetail: Bool {
        if case .silentHere = card.stage { return true }
        return card.stage == .waitingForTap
    }

    private var isQuestion: Bool { card.decision?.question == detail }

    /// The headline, the position and the detail line.
    private var words: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon)
                    .foregroundStyle(isLinkNote ? AppColors.listeningEvergreen : Color.white)
                    .accessibilityHidden(true)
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
                Spacer(minLength: 8)
                // The kept card's Change sits where a position would (#5554 Design, Screen 4); under the detail at large sizes.
                if !isLargeText, let change = card.headlineAction { changeButton(change) }
                if let position = card.trailingPosition {
                    Text(position)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .accessibilityIdentifier(isReview ? "review.progress" : "marginCard.position")
                }
            }
            // The detail, and under an assistant's question its own status line, share one colour.
            VStack(alignment: .leading, spacing: 4) {
                detailText
                    // An assistant's question is set in the serif title style, as the Design's board draws it (#6345).
                    .font(isQuestion ? .system(.title3, design: .serif).weight(.semibold) : .footnote)
                    // The transcript of a Margin waiting for a tap, or of a silent one the listener went to (#4934), is capped at every
                    // size, so Listen and Dismiss stay on the screen. An assistant's question is never capped: it is what the
                    // choices answer (#6345, audit 4 on b687538).
                    .lineLimit(card.decision != nil ? nil : capsDetail ? (isLargeText ? 4 : 2) : (isLargeText ? nil : 2))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    // VoiceOver reads the plain words. The inline icon (`detailText`) is only a picture of the control the words name.
                    .accessibilityLabel(detail)
                    .accessibilityFocused($focusedPart, equals: .detail)
                    .accessibilityIdentifier("marginCard.detail")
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
        // The written card turning into the kept card: the icon, the detail and Change cross-fade (#5554). Still under
        // Reduce Motion.
        .motionAnimation(.easeInOut(duration: 0.3), value: keptInApp)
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
            if isLargeText {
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

    private func rows(_ arrangement: [[PinnedMarginCard.Action]]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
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

    private func button(_ action: PinnedMarginCard.Action, fills: Bool) -> some View {
        // Held for a moment while a Margin is being recorded: dimmed by its style, not hidden.
        let held = action.job.followsNavigationLock && navigationLocked
        // The identifier goes on the button itself, not on a container around the switch (#2898).
        return styledButton(action, fills: fills)
            // On the button, not its label, so the row lays the hugging buttons out first.
            .layoutPriority(fills ? 0 : 1)
            .disabled(held)
            .accessibilityFocused($focusedPart, equals: .button(action.job))
            .accessibilityHint(action.hint)
            .accessibilityIdentifier(identifier(action.job))
    }

    /// The arrival preview's two looks (#5707): lime for the main button, dark with a hairline for the others.
    @ViewBuilder
    private func styledButton(_ action: PinnedMarginCard.Action, fills: Bool) -> some View {
        switch action.prominence {
        case .primary:
            Button { perform(action.job) } label: { label(action, fills: fills) }
                .buttonStyle(ListeningPrimaryButtonStyle())
        case .secondary:
            Button { perform(action.job) } label: { label(action, fills: fills) }
                .buttonStyle(ListeningSecondaryButtonStyle())
        case .quiet:
            Button { perform(action.job) } label: { Text(action.title).multilineTextAlignment(.center).minimumTapTarget() }
                .font(Self.quietFont)
                .foregroundStyle(.white.opacity(0.85))
        }
    }

    static let quietFont = Font.subheadline.weight(.semibold)

    /// No line limit and no shrinking: a title wider than its button wraps, centred.
    private func label(_ action: PinnedMarginCard.Action, fills: Bool) -> some View {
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
