import Foundation
import SessionKit
import SessionKitAudio

/// A catch-up run and the conductor it started with (#4785). Only that conductor's natural end shows the card, so a later
/// ordinary review on the same item can never end with "You're caught up".
struct ActiveCatchUp: Equatable {
    var run: CatchUpRun
    let conductor: ObjectIdentifier?
    /// The run's friend Margins whose voice started, so the end can say what stays new wherever the listener has browsed.
    var heardMarginIds: Set<String> = []
}

/// Catch-up (#4785): on an item the listener finished, a new reply to one of their own Margins plays by itself with only
/// what is new, pauses when the last reply ends and leaves a card that says no answer is owed. The rules are SessionKit's
/// (`ConversationCatchUp`, `CatchUpRun`, `PlayRule.catchUpStart`, `MarginMomentSequence.endsPaused`); this file starts
/// the run's session, feeds the run its events and hands the pinned card its words. It adds no store read beyond the one
/// `startItem` already makes.
extension Gate1AppModel {
    /// Where a catch-up run's session starts: the place to give back on Stop (the re-listen's place when one is resumed,
    /// nil for a new session).
    struct CatchUpStart {
        let returnToMediaTimeMs: Int?
    }

    /// Starts the session a catch-up run plays in (`PlayRule.catchUpStart`): a new one, even when the item is loaded, or a
    /// re-listen the listener left short of the end. A finished session, or one at 99% or more, is never moved. Nil when no
    /// session started (offline with the episode not downloaded, the Terms not answered, a recording): the replies stay new.
    /// When the Terms sheet holds the start, nil now, and `afterTerms` gets the start once the listener has answered (#6762).
    func startCatchUpSession(
        itemId: String, afterTerms: @escaping @MainActor (Gate1AppModel, CatchUpStart) -> Void
    ) -> CatchUpStart? {
        let before = snapshot.sessionId
        let start = startItemOrHoldForTerms(id: itemId, catchUp: true, thenAtPlace: { model, action in
            if let started = model.catchUpStart(after: action, itemId: itemId, before: before) { afterTerms(model, started) }
        }) // `startItem`'s own read of the sessions, no second one
        guard !start.heldForTerms else { return nil }
        return catchUpStart(after: start.action, itemId: itemId, before: before)
    }

    /// The session `action` started for a catch-up run, or nil when it didn't start.
    private func catchUpStart(after action: PlayRule.StartAction?, itemId: String, before: String?) -> CatchUpStart? {
        switch action {
        case .resume(let session)?:
            guard snapshot.itemId == itemId, snapshot.sessionId == session.id else { return nil }
            return CatchUpStart(returnToMediaTimeMs: reviewSourcePositionMs) // on the review's clock (#5409)
        case .startNew?:
            guard snapshot.itemId == itemId, let started = snapshot.sessionId, started != before else { return nil }
            return CatchUpStart(returnToMediaTimeMs: nil)
        case nil:
            return nil
        }
    }

    /// Notes the run that just started, keyed to the conductor that plays it.
    func beginCatchUpRun(itemId: String, entries: [SharedMarginReview.Entry]) {
        let ids = entries.map(\.marginId)
        let run = ConversationCatchUp.make(isFinished: true, entries: entries).map {
            CatchUpRun(itemId: itemId, catchUp: $0, friendMarginIds: ids, noun: sourceNoun, title: selectedItem.title)
        } ?? CatchUpRun(
            itemId: itemId, friendMarginIds: ids, senderName: nil, replyCount: 0, allReplies: false, noun: sourceNoun,
            title: selectedItem.title)
        catchUp = ActiveCatchUp(run: run, conductor: marginMomentConductor.map { ObjectIdentifier($0) })
        diagnostics["catchUp"] = "started:margins=\(ids.count)"
    }

    /// A catch-up run for `itemId` is playing, so a second tap starts nothing (the `burst` row).
    func catchUpRunIsPlaying(itemId: String) -> Bool {
        guard let catchUp, catchUp.run.isRunning, catchUp.run.itemId == itemId else { return false }
        return catchUp.conductor != nil && catchUp.conductor == marginMomentConductor.map { ObjectIdentifier($0) }
    }

    /// One event for the run. A run that stopped or was put away is let go.
    func noteCatchUp(_ event: CatchUpRun.Event) {
        guard var current = catchUp else { return }
        current.run.handle(event)
        switch current.run.state {
        case .stopped, .dismissed:
            catchUp = nil
            diagnostics["catchUp"] = "\(current.run.state == .stopped ? "stopped" : "dismissed")"
        case .running, .ended:
            if current != catchUp { catchUp = current }
        }
    }

    /// The listener moved the source: a skip, a scrub, a chapter jump, a Skim landing or a tap in the reader. A running
    /// Margin moment hears it as a new place (#1646, #1656), and a caught-up card is put away. One call for both, so a
    /// new transport path can't tell one and forget the other (#4785 audit).
    ///
    /// `byListener` is false for a move nobody asked for just now (the moment's own seeks, a quote found in the
    /// background), which Nearby Margins does not choose its list afresh for (#7114).
    func listenerMovedSource(byListener: Bool = true) {
        if byListener { listenerMoveCount &+= 1 }
        marginMomentConductor?.sourceMoved()
        noteCatchUp(.scrub)
        dropHeldCatchUpPlace(trigger: "moved") // after the run, a move is the listener's new place (#5238)
    }

    /// A compact command arrived (Lock Screen, AirPods, CarPlay, Watch, the playback screen's compact buttons). A move
    /// tells the Margin moment and puts the card away, and so does Play (`CatchUpRun.Event.event(for:sourceIsPlaying:)`).
    /// Called before any of the command's own early returns. A recording puts the card away only once it really began
    /// (`compactRecordingBegan`), so a refused one leaves it.
    func noteTransportCommand(_ command: CompactControlCommand) {
        // Every command from every surface; only a pause keeps a sleep timer's hold (#6391).
        sleepTimerFade.sourceHold.note(.listener(.command(command, pausesPlayback: activePlaybackIsPlaying)))
        if command.movesPlaybackPosition {
            listenerMoveCount &+= 1
            marginMomentConductor?.sourceMoved()
            dropHeldCatchUpPlace(trigger: "compact_move") // compact skips and seeks skip `listenerMovedSource` (#5238)
        }
        guard command != .beginInterjection else { return }
        if let event = CatchUpRun.Event.event(for: command, sourceIsPlaying: snapshot.status.isPlaybackActive) {
            noteCatchUp(event)
        }
    }

    /// A voice of the run played long enough to count as heard (#5701): that friend Margin is heard.
    func noteCatchUpVoiceHeard(_ marginId: String) {
        guard var current = catchUp, current.run.isRunning, current.run.friendMarginIds.contains(marginId) else { return }
        current.heardMarginIds.insert(marginId)
        catchUp = current
    }

    /// The conductor saw its last Margin end. Only the run's own conductor counts. What stays new is the run's friend
    /// Margins whose voice never played long enough to count as heard (#5701): cut off, unplayable, or skipped first; the listener's own parents never count.
    /// A re-listen's place ahead of the reply stays owed, held where the run stopped (#5238): one decision, which the
    /// card's sentence and the kept note both use.
    func catchUpRunReachedItsEnd(_ conductor: MarginMomentConductor) {
        guard let catchUp, catchUp.run.isRunning, catchUp.conductor == ObjectIdentifier(conductor) else { return }
        let stillNew = catchUp.run.friendMarginIds.filter { !catchUp.heardMarginIds.contains($0) }.count
        let held = CatchUpPlace.hold(reviewPlaces.owed(itemId: catchUp.run.itemId), sourceAtMediaTimeMs: reviewSourcePositionMs)
        if let held {
            reviewPlaces.owe(held)
            diagnostics["catchUp.place"] = "owed"
        }
        noteCatchUp(.completed(stillNew: stillNew, owedPlaceMs: held?.returnToMediaTimeMs))
        diagnostics["catchUp"] = "ended:still_new=\(stillNew)"
    }

    /// The open item's catch-up second button is "Continue": `PlayRule.catchUpStart` would resume a re-listen short of the
    /// end. From the sessions the open item already holds.
    func selectedItemCatchUpResumesARelisten() -> Bool {
        if case .resume = PlayRule.catchUpStart(sessions: selectedItem.sessions, addedAgainAt: addedAgainAt(forItem: selectedItem.id)) {
            return true
        }
        return false
    }

    /// The length of each own Margin a catch-up run on the open item plays before its reply, for the big button's minutes.
    func catchUpOwnParentLengthsMs(_ catchUp: ConversationCatchUp) -> [Int] {
        catchUp.ownParentLengthsMs(ownMargins: ownMargins(itemId: selectedItem.id)) { margin in
            margin.audioPath.flatMap(resolvedInterjectionAudioURL(for:)) != nil
        }
    }

    /// The caught-up card while the run's item is the one on Now.
    var caughtUpCard: PinnedMarginCard? {
        guard let catchUp, catchUp.run.itemId == snapshot.itemId else { return nil }
        return catchUp.run.card
    }
}
