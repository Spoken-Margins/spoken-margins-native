import AVFoundation
import Foundation
import SessionKit
import SessionKitAudio

/// What the pinned Margin card on the Now screen shows and does (#3220). The words are `PinnedMarginCard` and the
/// two-press rule is `NextMarginPress`, both in SessionKit; this reads the model's state into them and carries out
/// the press. It sits in its own file so `Gate1AppModel` does not grow.
extension Gate1AppModel {
    /// A friend's Margin after the playhead, in playing order, with its place in the episode (nil on a text item).
    /// Reads nothing unless the open item has a friend's Margin that can play.
    private var nextSharedMargin: (prompt: ImportedCommentaryPrompt, mediaTimeMs: Int?)? {
        guard hasEnabledImportedCommentary else { return nil }
        let prompts = importedCommentaryPrompts(includeAnnounced: true)
        if isMediaPlaybackSnapshot {
            // A Margin still waiting for its placement pass plays at the sender's time (#3059), so it counts too.
            func place(_ prompt: ImportedCommentaryPrompt) -> Int? {
                prompt.mediaTimeMs
            }
            guard let ms = NextMarginPress.nextMarginMs(after: snapshot.currentMediaTimeMs, among: prompts.compactMap(place)),
                  let prompt = prompts.first(where: { place($0) == ms }) else { return nil }
            return (prompt, ms)
        }
        // Text read aloud has no lead-in to seek to: Next Margin goes straight to the Margin.
        let from = snapshot.currentTextStart ?? -1
        let ahead = prompts.filter { ($0.interjection.resolution.localStartChar ?? -1) > from }
        guard let prompt = ahead.min(by: { ($0.interjection.resolution.localStartChar ?? .max) < ($1.interjection.resolution.localStartChar ?? .max) })
        else { return nil }
        return (prompt, nil)
    }

    /// The card, or nil when the slot is free. The slot is held for the whole of a friend's listen: a review or moment
    /// keeps its card between Margins, and with auto-play on the card shows the Margin still ahead, so the title below
    /// never moves when a Margin starts or ends.
    /// Whose card it is: a stop reached in play names its stop set (owner, 2026-12-18), a friend's Margin its friend.
    private static func cardSubject(_ prompt: ImportedCommentaryPrompt) -> PinnedMarginCard.Subject {
        prompt.layer.isStopLayer ? SilentMarginLanding.subject(for: prompt.layer) : .friend(SharedPacketArrival.senderName(prompt.senderLabel))
    }

    /// Whether a card holds the pinned slot above the title: the slot's own cards, never one that floats over the pane (a
    /// link note's, `Subject.floatsOverPane`, #6653 audit). The title's compact mode and the slot's other cards (the
    /// footnote card, the speech ask, "Hear what changed") give way only to a card in the slot: a floating card that made
    /// the title shrink or hid the speech ask would move Now's buttons all the same. `scripts/tests/test_floating_card_slot.py`
    /// keeps every such check on this.
    var marginCardHoldsSlot: Bool { pinnedMarginCard.map { !$0.subject.floatsOverPane } ?? false }

    /// A crossed Margin's count, "3 of 5"; an end mark of a stop set says "Good part ends here" instead (#6468).
    private static func cardPosition(_ prompt: ImportedCommentaryPrompt) -> String? {
        prompt.layer.isStopLayer && prompt.interjection.isEndStop
            ? CollectionStopTrail.endTag : PinnedMarginCard.position(prompt.index, of: prompt.count)
    }

    var pinnedMarginCard: PinnedMarginCard? {
        if let playing = playingImportedCommentary {
            let stage: PinnedMarginCard.Stage
            switch importedCommentaryPhase {
            case .loading: stage = .loading
            case .playing: stage = playing.interjection.isWritten ? .reading : .speaking // a synthetic voice is never "speaking" (#3365)
            case .paused: stage = .voicePaused
            case .failed: stage = .failed
            }
            let trailCard = crossedTrailCard(for: playing.interjection.id)
            return PinnedMarginCard(
                subject: Self.cardSubject(playing), stage: stage,
                position: trailCard?.position ?? Self.cardPosition(playing), voiceTime: playingVoiceTime,
                noun: sourceNoun, nextPress: nextMarginPress, canStartEarlier: stage == .speaking && startEarlierPlanForPlayingSharedMargin != nil,
                decision: cardDecision(playing.interjection, in: playing.layer))
        }
        if let pending = pendingImportedCommentary {
            // A stop crossed on a collection's stop trail counts the trail and offers Next Stop (#5872).
            let trailCard = crossedTrailCard(for: pending.interjection.id)
            return PinnedMarginCard(
                subject: Self.cardSubject(pending), stage: .waitingForTap,
                position: trailCard?.position ?? Self.cardPosition(pending), noun: sourceNoun,
                stopTrailNext: trailCard?.next, decision: cardDecision(pending.interjection, in: pending.layer))
        }
        // A choice just tapped: the card that asked stays 5 s with what was answered and Undo (#6345).
        if let answered = decisionAnsweredCard { return answered }
        if let moment = marginMoment {
            let current = moment.playing ?? moment.target
            let run: PinnedMarginCard.Run = moment.isReview ? .review : hearItLandRun(forMomentTarget: moment.target.marginId)
            let subject: PinnedMarginCard.Subject = current.isYours || !moment.isReview && current.label == nil
                ? .yours : .friend(current.label) // `Subject` drops every stand-in, "a friend" included
            let position = CantPlayListening.cardPosition(in: moment) // a review counts its Margins; one Margin is never "1 of 1"
            if moment.isPlayingMargin {
                // The episode's words before a Margin (#3392) are not the friend's: the card never says they wrote or spoke them.
                let sounding: PinnedMarginCard.Stage = CantPlayListening.isWordsStep(moment) ? .loading : (current.isReadAloud ? .reading : .speaking)
                return PinnedMarginCard(
                    subject: subject, stage: marginMomentVoiceIsPaused ? .voicePaused : sounding, position: position,
                    voiceTime: playingVoiceTime, noun: sourceNoun, nextPress: nextMarginPress, run: run,
                    chainsWithoutLeadIn: CantPlayListening.isCantPlayListening(moment), canStartEarlier: marginMomentStartEarlierPlan != nil)
            }
            // A plain moment that has played its Margin keeps listening for the others: the slot stays, saying so. A silent Margin
            // the listener has just gone to comes first, so a Skim to a note after a spoken Margin still shows its card (#4938).
            if !moment.isReview, moment.phase == .listening {
                if let landing = slotSilentMarginLanding { return silentLandingCard(landing) }
                return PinnedMarginCard(subject: .yours, stage: .upNext(msRemaining: nil, arrival: .playsByItself), position: nil, noun: sourceNoun, run: run)
            }
            // On the moment's own clock: an article read aloud counts a review in narration time too (#5409).
            let remaining = moment.msUntilTarget(currentMediaTimeMs: moment.review == nil ? (marginMomentPositionMs ?? moment.startMediaTimeMs) : marginMomentPositionMs)
            return PinnedMarginCard(subject: subject, stage: .comingUp(msRemaining: remaining), position: position, noun: sourceNoun,
                nextPress: nextMarginPress, run: run, targetLeadInMs: moment.target.leadInMs,
                canStartEarlier: marginMomentStartEarlierPlan != nil)
        }
        // Margins off for this listen (#5689): no landing, saved, caught-up or up-next card rises. A card the listener asked
        // for above (a Margin playing, waiting or in its moment) only comes from a start that turned Margins back on.
        guard allowsAutomaticMargin(itemId: selectedItem.id) else { return nil }
        // A friend's Margin the listener went to that is never read aloud: its words, while the source is still near it (#4934).
        if let landing = slotSilentMarginLanding { return silentLandingCard(landing) }
        if let saved = friendAnswerSavedCard ?? hearItLandWrittenCard { return saved }
        // After a catch-up run, the card that says no answer is owed, ahead of any heard Margin still ahead (#4785).
        if let caughtUp = caughtUpCard { return caughtUp }
        // Auto-play off still holds the slot: Next Margin is reachable between Margins and the title never moves.
        guard let next = nextSharedMargin else { return friendLastMarginCard }
        let remaining = next.mediaTimeMs.flatMap { ms in snapshot.currentMediaTimeMs.map { max(0, ms - $0) } }
        let arrival = sharedMarginArrival(next.prompt)
        return PinnedMarginCard(
            subject: .friend(SharedPacketArrival.senderName(next.prompt.senderLabel)), stage: .upNext(msRemaining: remaining, arrival: arrival),
            position: PinnedMarginCard.position(next.prompt.index, of: next.prompt.count), noun: sourceNoun, nextPress: nextMarginPress,
            targetLeadInMs: next.prompt.interjection.senderLeadInMs)
    }

    /// The silent landing whose card takes the slot: never one that floats (a link note's). Play raises that one by itself,
    /// so it must not take the place of the countdown, saved, caught-up or last-Margin card (#6849 audit, #6478).
    private var slotSilentMarginLanding: SilentMarginLanding? {
        shownSilentMarginLanding.flatMap { $0.subject.floatsOverPane ? nil : $0 }
    }

    /// The card that floats over Now, beside whatever the slot holds: a link note's. A friend's Margin waiting or
    /// sounding hides it (one still counting down does not, #7083), as does Margins off for this listen (#5689).
    var floatingMarginCard: PinnedMarginCard? {
        guard playingImportedCommentary == nil, pendingImportedCommentary == nil,
              QuoteLinkNotes.mayShow(during: marginMoment),
              allowsAutomaticMargin(itemId: selectedItem.id),
              let landing = shownSilentMarginLanding, landing.subject.floatsOverPane else { return nil }
        return silentLandingCard(landing)
    }

    /// The card for a silent landing: the words of the note the source has reached (a burst of your own notes shows each in turn, #4938).
    private func silentLandingCard(_ landing: SilentMarginLanding) -> PinnedMarginCard {
        let playhead = silentMarginLandingPlayhead ?? landing.position
        var card = landing.card(noun: sourceNoun, playhead: playhead)
        // A decision Skim landed on shows its question and choices (#6345).
        let shownId = landing.shownNote(playhead: playhead).marginId
        if let row = sharedMarginRows.first(where: { $0.interjection.id == shownId && $0.layer.isStopLayer }) {
            card.decision = cardDecision(row.interjection, in: row.layer)
        }
        return card
    }

    /// An assistant's question for the card, with the answer the listener already gave (#6345). Nil for any other Margin.
    private func cardDecision(_ record: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer) -> PinnedMarginCard.Decision? {
        guard layer.isStopLayer, record.decision != nil else { return nil }
        let related = DecisionAnswers.related(
            to: layer, layers: selectedItem.importedCommentaryLayers, records: selectedItem.importedCommentaryInterjections)
        return DecisionAnswers.cardDecision(for: record, in: layer, margins: decisionAnswerMargins, related: related)
    }

    /// The friend's Margin an ordinary countdown card is about (no Margin moment), so the card's line can say how its
    /// place may be off (#4175). Nil while a moment holds the card.
    var pinnedCardUpNextPrompt: ImportedCommentaryPrompt? {
        marginMoment == nil ? nextSharedMargin?.prompt : nil
    }

    /// What the open source is called on the card: from the open item's own stored facts (the Library row's), else from
    /// whether it plays as media. Never hard-coded to "episode" (#3597).
    var sourceNoun: SourceNoun {
        if let row = libraryItems.first(where: { $0.id == snapshot.itemId }) {
            return SourceNoun(mediaType: row.mediaType, sourceReference: row.sourceReference, sourceReferenceType: row.sourceReferenceType)
        }
        return isMediaPlaybackSnapshot ? .episode : .text
    }

    /// What the card's Next Margin would do now: from the press rule, or straight to the Margin on text read aloud,
    /// which has no lead-in (`goToNextMargin`). `.unavailable` when there is no later Margin to go to.
    var nextMarginPress: NextMarginPress {
        if marginMoment == nil, !isMediaPlaybackSnapshot { return nextSharedMargin != nil ? .playMarginNow : .unavailable }
        guard let context = nextMarginContext else { return .unavailable }
        return NextMarginPress.press(context)
    }

    /// How far through the sounding Margin voice is, from whichever player has it: a moment's (the conductor) or a
    /// friend's that plays by itself.
    private var playingVoiceTime: String? {
        if let reading = marginMomentConductor?.voiceReading {
            return PinnedMarginCard.voiceTime(current: reading.current, duration: reading.duration)
        }
        if playingImportedCommentary != nil, let item = marginVoicePlayer.currentPlayer?.currentItem {
            return PinnedMarginCard.voiceTime(current: item.currentTime().seconds, duration: item.duration.seconds)
        }
        return nil
    }

    /// What happens when the episode reaches `prompt`, from the same facts the offer uses, so the card and Next Margin
    /// never promise what the offer will not do.
    private func sharedMarginArrival(_ prompt: ImportedCommentaryPrompt) -> PinnedMarginCard.Arrival {
        .forMargin(prompt, offers: sharedMarginOffers, revealMode: effectiveRevealMode(prompt))
    }

    private var nextMarginContext: NextMarginPress.Context? {
        if let moment = marginMoment {
            return moment.isPlayingMargin
                ? .momentVoice(isReview: moment.isReview, isLastMargin: moment.unplayed.isEmpty)
                : .momentLeadIn(
                    isReview: moment.isReview, positionMs: marginMomentPositionMs, targetMs: moment.target.mediaTimeMs, // the moment's clock (#5409)
                    targetLeadInMs: moment.target.leadInMs, runUpStartMs: moment.targetRunUpStartMediaTimeMs)
        }
        guard let next = nextSharedMargin else { return nil }
        guard let ms = next.mediaTimeMs else { return nil }
        return .sharedPlayback(
            positionMs: snapshot.currentMediaTimeMs, nextMarginMs: ms, arrival: sharedMarginArrival(next.prompt),
            nextLeadInMs: next.prompt.interjection.senderLeadInMs)
    }

    /// The card's Next Margin: the first press goes to the next Margin's lead-in, the second goes straight to the
    /// Margin (#460).
    func goToNextMargin() {
        guard !recordingNavigationIsLocked else { return }
        sleepTimerFade.sourceHold.note(.listener(.leftVoice)) // the card's Next Margin (#6391)
        if marginMoment == nil, !isMediaPlaybackSnapshot {
            guard let next = nextSharedMargin else { return }
            playSharedMarginNow(next.prompt)
            return
        }
        guard let context = nextMarginContext else { return }
        switch NextMarginPress.press(context) {
        case .unavailable: return
        case .playMarginNow:
            if marginMoment != nil { playMarginMomentNow() } else if let next = nextSharedMargin { playSharedMarginNow(next.prompt) }
        case .skipVoice:
            skipMarginMomentVoice()
        case .seekToLeadIn(let ms) where marginMoment != nil:
            // A review's episode plays on between Margins and nothing hops ahead by itself: this tap is the hop. The
            // review's own Margin plays when the episode reaches it, so nothing is marked or dismissed here.
            listenerMovedSource()
            seekMarginMomentSource(toPosition: ms) // the lead-in is on the moment's clock: text read aloud seeks by character (#5409)
        case .seekToLeadIn(let ms):
            // An announced Margin is not offered when the episode crosses it again, so give it back first: the lead-in
            // the press goes to must end with the Margin playing (#460).
            if let next = nextSharedMargin { sharedMarginOffers.markUnannounced([next.prompt.id]) }
            if playingImportedCommentary != nil { stopImportedCommentaryPlayback(resumeSource: true) }
            dismissPendingImportedCommentary()
            seekMedia(toMediaTimeMs: ms)
        }
    }

    // MARK: Start a minute earlier (#4171)

    /// The plan for "Start a minute earlier" in a running moment or review: the Margin playing, or the target while the
    /// playhead is inside its run-up (`MarginMomentSequence.startEarlierPlan`). Media only: an article read aloud counts its
    /// moment in characters, where "a minute" means nothing.
    private var marginMomentStartEarlierPlan: StartEarlier.Plan? {
        guard let moment = marginMoment, !marginMomentClock.isNarratedText, isMediaPlaybackSnapshot else { return nil }
        return moment.startEarlierPlan(currentMediaTimeMs: snapshot.currentMediaTimeMs)
    }

    /// A friend's Margin playing by itself as the episode reached it, as a review entry: where it plays, and whether that
    /// place is a best guess. Nil on a text item or for a Margin with no place in the episode.
    private var playingSharedMarginEntry: SharedMarginReview.Entry? {
        guard marginMoment == nil, isMediaPlaybackSnapshot, let playing = playingImportedCommentary else { return nil }
        return StartEarlier.entries(playing: playing, waiting: [], among: []).first
    }

    /// Ordinary playback had no run-up before that Margin, so the press gives it one minute (`StartEarlier.plan`, `R = 0`).
    private var startEarlierPlanForPlayingSharedMargin: StartEarlier.Plan? {
        playingSharedMarginEntry.flatMap { StartEarlier.plan(for: $0.anchor, runUpMs: 0) }
    }

    /// The card's "Start a minute earlier": in a running moment or review, the conductor plays the Margin again after a
    /// run-up one minute longer, keeping the review's count and its return place. For a friend's Margin playing by itself,
    /// a review of that one Margin starts with a one-minute run-up, and the episode plays on after it. The rule is
    /// `StartEarlier` in SessionKit; this only routes the press.
    func startMarginEarlier() {
        guard !recordingNavigationIsLocked else { return }
        if let conductor = marginMomentConductor {
            guard let plan = marginMomentStartEarlierPlan else { return }
            conductor.restartLonger(plan)
            diagnostics["marginMoment.startEarlier"] = "lead_in_ms=\(plan.leadInMs)"
            return
        }
        guard let playing = playingImportedCommentary, let entry = playingSharedMarginEntry, let itemId = snapshot.itemId,
              let plan = StartEarlier.plan(for: entry.anchor, runUpMs: 0) else { return }
        // The friend's Margins crossed with this one and still waiting their turn play after it (audit on #5093).
        let entries = StartEarlier.entries(
            playing: playing, waiting: sharedMarginOffers.waitingIDs, among: importedCommentaryPrompts(includeAnnounced: true))
        reviewNewMargins(itemId: itemId, thenContinue: true, entries: entries, startingEarlier: plan)
        diagnostics["marginMoment.startEarlier"] = "lead_in_ms=\(plan.leadInMs);from=auto_play"
    }

    /// Goes to a friend's Margin and plays it, whether the listener asked from the card or the episode got there.
    /// False when the jump failed; it has told the listener why.
    @discardableResult
    func playSharedMarginNow(_ prompt: ImportedCommentaryPrompt) -> Bool {
        if playingImportedCommentary != nil { stopImportedCommentaryPlayback(resumeSource: true) } // the episode comes back, so the jump reads it as playing
        dismissPendingImportedCommentary()
        guard jumpToImportedCommentary(interjectionID: prompt.interjection.id) else { return false }
        listenToPendingImportedCommentary()
        return true
    }
}
