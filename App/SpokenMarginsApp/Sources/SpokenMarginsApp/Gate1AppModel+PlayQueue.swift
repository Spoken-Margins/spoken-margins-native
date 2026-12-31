import Foundation
import SessionKit

/// The listener's play queue (#1990): "Play Next" and "Add to Queue" in the item menu, and the next queued item starting
/// when the one playing finishes. The queue is one small file in Application Support, so the database is unchanged and the
/// last shipped build opens it as before.
@MainActor
enum PlayQueueController {
    private(set) static var queue: PlayQueue?
    /// The item the queue's advance is starting, from the moment the advance chooses it until its start has run, started
    /// or refused (#5736). Memory only: after a relaunch nothing is in flight. "Next" is held while it is set, so a tap in
    /// that gap can't start the item after it.
    static var advanceInFlight: String?
    /// A source end a review took to play its last Margins (#7170): the queue moves on when the source would have carried
    /// on. Held here, not on the review, so a review closed early (Margins off, another voice) doesn't lose it.
    static var heldSourceEnd: (previous: SessionSnapshot, current: SessionSnapshot)?
    /// The item a minutes sleep timer was carried into by the queue's advance (#5736). Memory only, never written to the
    /// queue file. The first start of this item to reach a session keeps the timer and consumes the carry; a start of any
    /// other item, a later start, Turn Off and the timer's end clear it.
    static var carriedSleepTimerItemId: String?
    /// The item the advance is starting, kept in the queue until its start reaches a session, so a refused start or a
    /// quit in between never loses it. Memory only; the queue file's format is unchanged.
    static var pendingStart = PlayQueuePendingStart()

    static func current(_ model: Gate1AppModel) -> PlayQueue {
        if let queue { return queue }
        let loaded = store(model)?.load() ?? PlayQueue()
        queue = loaded
        PlayQueueState.shared.itemIds = loaded.itemIds
        return loaded
    }

    static func update(_ model: Gate1AppModel, _ change: (inout PlayQueue) -> Void) {
        var value = current(model)
        change(&value)
        queue = value
        PlayQueueState.shared.itemIds = value.itemIds
        do { try store(model)?.save(value) } catch { model.diagnostics["playQueueSave"] = "failed: \(SafeErrorText.describe(error))" }
    }

    /// Applies a change from the pending start, writing the file only when the queue changed. Does nothing (and reads
    /// nothing) while no start is pending, so a snapshot tick costs nothing.
    static func settleStart(_ model: Gate1AppModel, _ change: (inout PlayQueuePendingStart, inout PlayQueue) -> Bool) {
        guard pendingStart.itemId != nil else { return }
        var value = current(model)
        guard change(&pendingStart, &value) else { return }
        update(model) { $0 = value }
    }

    /// Takes deleted items out of the queue and its file, so one imported again under the same id (a packet's id is
    /// deterministic) does not come back into a queue it had been deleted from (#4227). Writes nothing when none is queued.
    static func forget(_ model: Gate1AppModel, itemIds: [String]) {
        let queued = current(model)
        guard itemIds.contains(where: { queued.contains($0) }) else { return }
        update(model) { $0.removeAll(in: itemIds) }
    }

    private static func store(_ model: Gate1AppModel) -> PlayQueueStore? {
        guard let directory = try? model.applicationSupportDirectory() else { return nil }
        return PlayQueueStore(fileURL: directory.appending(path: "play-queue.json"))
    }
}

/// The queue's ids as views watch them (#1990), so the Library entry and the queue screen follow every change without a
/// flag on `Gate1AppModel`. `PlayQueueController` is the only writer.
@MainActor
final class PlayQueueState: ObservableObject {
    static let shared = PlayQueueState()
    @Published fileprivate(set) var itemIds: [String] = []
}

extension Gate1AppModel {
    /// Loads the queue file once, so the Library can show its entry at launch.
    func loadPlayQueue() { _ = PlayQueueController.current(self) }

    /// Plays a queued item now, from the queue screen. It leaves the queue once it has started, as it does when it
    /// starts by advancing. A start that was refused (recording a Margin, an episode not downloaded while offline) keeps
    /// its place in the queue.
    func playQueuedItemNow(itemId: String) {
        // Held by the Terms sheet, it leaves the queue once the answer has started it (#6762).
        let leaveQueue: @MainActor (Gate1AppModel) -> Void = { model in PlayQueueController.update(model) { $0.remove(itemId) } }
        guard !startItemOrHoldForTerms(id: itemId, thenAtPlace: { model, _ in leaveQueue(model) }).heldForTerms else { return }
        guard snapshot.itemId == itemId else { return }
        leaveQueue(self)
    }

    /// The queued item the chapter row's "Next in queue" starts, or nil where it isn't offered (#3914). Not while a Skim
    /// summary plays: the slot is dimmed then even with a chapter ahead, and it must not turn into Next in queue
    /// on an earlier chapter. Not while the queue is advancing by itself either: it has chosen the next item and starts it
    /// a moment later (the item stays queued until that start reaches a session), and a tap in that gap would start it
    /// twice or race the advance's own start. A finished item the queue didn't advance from (a sleep timer held it, #5736, or a
    /// relaunch) offers Next, so the listener can start the morning's first item.
    var chapterRowQueuedNextId: String? {
        guard snapshot.skimBridgeState == nil, PlayQueueController.advanceInFlight == nil else { return nil }
        return PlayQueueController.current(self).nextToStart(
            playing: snapshot.itemId, starting: activeItemId, isAvailable: { id in libraryItems.contains { $0.id == id } })
    }

    /// The dock's Next control (#5357): offered whenever the chapter row's "Next in queue" could start an item, on every
    /// chapter and item kind, and dimmed under the chapter row's own navigation lock.
    var queueSkipControl: QueueSkipControl.State {
        QueueSkipControl.state(hasQueuedNext: chapterRowQueuedNextId != nil,
                               navigationLocked: recordingNavigationIsLocked || playingImportedCommentary != nil)
    }

    /// Starts the item "Next in queue" was drawn for, through the queue screen's own path (#3914): the item's own place,
    /// the sleep timer cancelled, the old session ended as for any new start (so it keeps its place and isn't finished),
    /// and the item leaving the queue once it has started. `expectedId` is the item the button showed; if the queue has
    /// moved on since (a second tap, or the queue advancing by itself at the end), nothing starts.
    ///
    /// Skipped near its end, the item left behind is marked complete as Mark complete does, banner and Undo included
    /// (#5835). A start that is refused or held for the Terms marks nothing. A Spoken Note may start a moment later,
    /// through its chosen version, so the skip to one counts as soon as it is accepted.
    func playNextQueuedItem(expectedId: String) {
        guard chapterRowQueuedNextId == expectedId else { return }
        let finishing = nearlyFinishedPlayingItemId // read before the start replaces the playing item
        playQueuedItemNow(itemId: expectedId)
        let routed = expectedId.hasPrefix(SpokenNoteItem.itemId(forNoteId: ""))
        if let finishing, snapshot.itemId == expectedId || routed { markItemCompleted(id: finishing) }
    }

    /// The playing item when its playhead is near the end (`SkipCompletionRule`), else nil. A Skim summary or a
    /// generated turn is not the item's own audio, so neither counts.
    private var nearlyFinishedPlayingItemId: String? {
        guard let itemId = snapshot.itemId, let page = skimPage(itemId) else { return nil }
        let position = playbackClock.position
        if isMediaPlaybackSnapshot {
            return SkipCompletionRule.isNearEnd(
                mediaTimeMs: position.mediaTimeMs, durationMs: snapshot.currentPlaybackDurationMs) ? itemId : nil
        }
        guard snapshot.targetType == TargetType.itemTextTTS.rawValue else { return nil }
        let length = page.timelineSource.characterCount > 0 ? page.timelineSource.characterCount : page.text.count
        return SkipCompletionRule.isNearEnd(
            textOffset: position.textStart, textLength: length, playbackSpeed: snapshot.playbackRate) ? itemId : nil
    }

    func removeFromQueue(itemId: String) {
        PlayQueueController.update(self) { $0.remove(itemId) }
    }

    func moveInQueue(fromOffsets source: IndexSet, toOffset destination: Int) {
        let available = Set(libraryItems.map(\.id))
        PlayQueueController.update(self) {
            $0.prune(isAvailable: { available.contains($0) }) // the rows on screen are the queue, with no hidden items
            $0.move(fromOffsets: source, toOffset: destination)
        }
    }

    /// Permanent delete takes the items' ids out of the play queue's file (#4227); until now the file kept them until the
    /// next reorder or advance.
    func removeFromQueue(deletedItemIds ids: [String]) {
        PlayQueueController.forget(self, itemIds: ids)
    }

    /// At launch, after the interrupted deletes are finished: queued ids that belong to no item are taken out. A delete
    /// that was killed after the rows went and before `removeFromQueue(deletedItemIds:)` ran leaves such ids. The store is
    /// read by the caller, off the main thread; here, on the main actor, an id the app's own lists hold is never taken
    /// out, so an item added while the read ran keeps its place.
    func pruneQueueOfDeletedItems(storedIds: Set<String>) {
        let known = Set(libraryItems.map(\.id)).union(recentlyDeletedItems.map(\.id))
        let orphans = PlayQueueOrphans.orphans(in: PlayQueueController.current(self), storedIds: storedIds, knownNow: known)
        guard !orphans.isEmpty else { return }
        PlayQueueController.forget(self, itemIds: orphans)
    }

    func clearPlayQueue() {
        PlayQueueController.update(self) { $0.clear() }
    }

    /// - Parameter onBanner: the Added banner's Play next (#5876) puts "<title> plays next." on the banner in its place;
    ///   the row and menu actions keep the status line only.
    func queuePlayNext(itemId: String, onBanner: Bool = false) {
        PlayQueueController.update(self) { $0.playNext(itemId) }
        let line = "\(queuedTitle(itemId)) plays next."
        if onBanner { reportConfirmation(line, naming: queuedTitle(itemId)) } else { reportSuccess(line) }
    }

    func queueAppend(itemId: String) {
        PlayQueueController.update(self) { $0.append(itemId) }
        reportSuccess(QueueRowAction.add.banner(title: queuedTitle(itemId)))
    }

    func queuedTitle(_ itemId: String) -> String {
        libraryItems.first(where: { $0.id == itemId })?.title ?? "Untitled"
    }

    /// A review that still owes a Margin when its source ends plays it before anything follows the end (#7170). A
    /// catch-up run ends paused and never moves the queue (#4785).
    private func reviewTakesSourceEnd(from previous: SessionSnapshot, to current: SessionSnapshot) -> Bool {
        guard PlayQueueAdvance.shouldAdvance(from: previous, to: current),
              let conductor = marginMomentConductor, conductor.sequence.itemId == current.itemId,
              conductor.sourceEnded(atMediaTimeMs: marginMomentPositionMs(in: current)) else { return false }
        PlayQueueController.heldSourceEnd = conductor.sequence.review?.endsPaused == true ? nil : (previous, current)
        return true
    }

    /// The source is to carry on after a Margin, but it ended under the review: the queue moves on instead. False when
    /// nothing is held, or the source is no longer where it ended (the listener moved it).
    func moveQueueOnAfterReview() -> Bool {
        guard let held = PlayQueueController.heldSourceEnd else { return false }
        guard sourceIsStill(at: held.current) else {
            PlayQueueController.heldSourceEnd = nil
            return false
        }
        guard marginMomentConductor?.sequence.isUnfinishedReview != true else { return true } // its Margins come first
        // On the next turn, looking again: Skim Back carries the source on and then moves it, both in this one.
        Task { @MainActor [weak self] in
            guard let self, let held = PlayQueueController.heldSourceEnd else { return }
            PlayQueueController.heldSourceEnd = nil
            guard sourceIsStill(at: held.current) else { return }
            hangTelemetry.labels.scoped("playQueueAdvance") { playQueueSnapshotChanged(from: held.previous, to: held.current) }
        }
        return true
    }

    private func sourceIsStill(at ended: SessionSnapshot) -> Bool {
        snapshot.sessionId == ended.sessionId && snapshot.phase == .finished
            && snapshot.currentMediaTimeMs == ended.currentMediaTimeMs && snapshot.currentTextStart == ended.currentTextStart
    }

    /// Starts the next queued item when the one that was playing reaches its end. A sleep timer decides first (#5736):
    /// End of Item, End of Chapter and minutes whose time is up stop at the end and start nothing; minutes with time
    /// left let the queue move on and keep their deadline in the next item. Each end is recorded in Diagnostics as
    /// `playQueue.advance` (advanced, or skipped with its reason; no ids or titles), so an export says why a queue did
    /// not move on (#5358).
    func playQueueSnapshotChanged(from previous: SessionSnapshot, to current: SessionSnapshot) {
        // The advance's item leaves the queue once a session of its own is seen (a routed Spoken Note's start comes later).
        PlayQueueController.settleStart(self) { $0.snapshotChanged(&$1, itemId: current.itemId, sessionId: current.sessionId) }
        let available = Set(libraryItems.map(\.id))
        let isAvailable: (String) -> Bool = { available.contains($0) }
        let gate = SleepTimerPolicy.queueGate(state: sleepTimerState, now: Date())
        if reviewTakesSourceEnd(from: previous, to: current) { return sleepTimerReachedItemEnd(gate) } // the Margins left still play
        guard let decision = PlayQueueAdvance.decision(
            from: previous, to: current, gate: gate,
            queueHasNext: PlayQueueController.current(self).peekNext(isAvailable: isAvailable) != nil
        ) else { return }
        guard decision.advances else {
            recordDeveloperDiagnostic("playQueue.advance", decision.diagnosticFields)
            // The item has ended (the finish edge, or a stop at its end with no finish edge): a timer that said to stop
            // here is done, whether or not anything is queued.
            sleepTimerReachedItemEnd(gate)
            return
        }
        // The item stays queued until its start reaches a session: a refused start (recording a Margin, a streamed-only
        // episode offline) keeps its place, and a quit before the start leaves the file holding it.
        let replacing = current.sessionId
        var first: String?
        PlayQueueController.update(self) {
            first = PlayQueueController.pendingStart.beginAdvance(in: &$0, isAvailable: isAvailable, replacing: replacing)
        }
        guard let first else { return }
        let carriesTimer = decision == .advanceCarryingSleepTimer
        PlayQueueController.advanceInFlight = first
        PlayQueueController.carriedSleepTimerItemId = carriesTimer ? first : nil
        // After this snapshot change has settled: starting a session writes the snapshot again. The queue moved on
        // by itself, so no new publisher page is read for it (#4640, the 2026-10-21 rule).
        Task { @MainActor [weak self] in
            guard let self else { PlayQueueController.advanceInFlight = nil; return }
            // One pass over the queue: an item that can't start now keeps its place and the next one is tried, so it
            // never blocks the items behind it; a refusal for every item (recording a Margin) stops at the first. The
            // whole pass (the starts and the queue file it writes) is labelled, so a stall in it names the advance (#2255).
            let last = hangTelemetry.labels.scoped("playQueueAdvance") {
                PlayQueueAdvanceRun.run(choose: { refused in
                    guard !refused.isEmpty else { return first }
                    var next: String?
                    PlayQueueController.update(self) {
                        next = PlayQueueController.pendingStart.beginAdvance(
                            in: &$0, isAvailable: isAvailable, skipping: refused, replacing: replacing)
                    }
                    if let next {
                        PlayQueueController.advanceInFlight = next
                        PlayQueueController.carriedSleepTimerItemId = carriesTimer ? next : nil
                    }
                    return next
                }, tryStart: { self.tryQueueAdvanceStart($0) })
            }
            guard let last else { return }
            recordDeveloperDiagnostic("playQueue.advance",
                                      (last.attempt == .started ? decision : .skipped(.startRefused)).diagnosticFields)
            guard last.attempt == .routed else { return }
            // A Spoken Note may be started a moment later through its chosen version (`startSpokenNoteThroughChosenVersion`):
            // the advance stays in flight, and the carried timer stays keyed to it, until that start reaches a session
            // (`cancelSleepTimerUnlessCarried` ends the gap), with a ceiling so Next can't stay held if it never comes.
            // Past the ceiling the start is still watched for, so a late one takes the note out of the queue.
            try? await Task.sleep(for: .seconds(30))
            hangTelemetry.labels.scoped("playQueueAdvance") { endQueueAdvance(last.itemId, outcome: .awaitingRoutedStart) }
        }
    }

    /// One start of the advance's pass: started, refused for this item only (the next one is tried), refused for every
    /// item (a Margin being recorded), or a Spoken Note handed to its chosen version's start.
    private func tryQueueAdvanceStart(_ next: String) -> PlayQueueAdvanceRun.Attempt {
        _ = startItem(id: next, trigger: .queueAdvance) // labelled by the pass that calls this
        if snapshot.itemId == next { // `activeItemId` is set before a start that can still be refused
            endQueueAdvance(next, outcome: .started)
            // Nobody tapped this stop, so it isn't listened for (#6505).
            StopHearingGate.withoutHearing { landOnFirstTrailStop(ifOnTrailFor: next) } // on a collection's stop trail, the next source opens at its first stop (#5872)
            return .started
        }
        if next.hasPrefix(SpokenNoteItem.itemId(forNoteId: "")) { return .routed }
        endQueueAdvance(next, outcome: .refused)
        return recordingNavigationIsLocked ? .refusedAll : .refused
    }

    /// The advance into `next` is over. A start that never reached a session (refused, or a Spoken Note's routed start
    /// that never came) leaves no carry behind, so a later start of that item clears the timer like any other (#5736
    /// Behaviour 9; audit on 125b513), and keeps the item's place in the queue; a started one leaves the queue.
    private func endQueueAdvance(_ next: String, outcome: PlayQueuePendingStart.Outcome) {
        PlayQueueController.settleStart(self) { $0.startEnded(next, outcome: outcome, in: &$1) }
        if PlayQueueController.advanceInFlight == next { PlayQueueController.advanceInFlight = nil }
        if outcome != .started, PlayQueueController.carriedSleepTimerItemId == next { PlayQueueController.carriedSleepTimerItemId = nil }
    }
}
