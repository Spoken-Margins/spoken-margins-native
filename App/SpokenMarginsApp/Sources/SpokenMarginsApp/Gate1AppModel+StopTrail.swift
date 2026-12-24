import Foundation
import SessionKit
import SessionKitFeeds

/// The trail the listener is on (#5872): which collection's stops they are playing and the stop they reached, kept
/// between launches so Continue the Stops resumes it (J2).
@MainActor
final class StopTrailState: ObservableObject {
    static let shared = StopTrailState()

    @Published private(set) var place: CollectionStopTrailPlace?
    /// The listener is on the trail now: set by Play the Stops, cleared by any other start (Play All, a row's ▶, an item
    /// opened elsewhere) and at the last stop. Not kept across launches: after a relaunch Continue the Stops resumes it.
    /// Off the trail, next-track, Skim and the queue do what they did before (J8).
    @Published private(set) var isActive = false
    /// Set while the trail itself starts a source, so that start doesn't end the trail.
    var isStartingFromTrail = false
    /// A trail stop the playhead crossed in play, with the words its card shows ("Stop 2 of 23", Next Stop), taken once
    /// when it was crossed: the stop cue's card counts the trail, not its set (#5872, audit on 74ee2b4).
    var crossedCard: (stopID: String, position: String?, next: String?)?
    /// The last trail read, kept a moment so the mini-player's tick doesn't rebuild it each time.
    private var cache: (collectionID: String, at: Date, trail: CollectionStopTrail)?
    /// Stops the listener moved past with Next Stop, per collection, for What next?'s "Stops you skipped".
    @Published private(set) var skipped: [String: [String]]
    private let defaults: UserDefaults
    static let skippedKey = "collectionStopTrailSkippedV1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        place = CollectionStopTrailPlace(stored: defaults.string(forKey: CollectionStopTrailPlace.defaultsKey))
        skipped = (defaults.dictionary(forKey: Self.skippedKey) as? [String: [String]]) ?? [:]
    }

    func begin(collectionID: String, stopID: String?) {
        save(CollectionStopTrailPlace(collectionID: collectionID, stopID: stopID))
        isActive = true
    }

    /// Leaves the trail; its saved place stays for Continue the Stops.
    func deactivate() {
        if isActive { isActive = false }
    }

    /// The trail of `collectionID`, rebuilt at most once a second (`build` reads every stop row in the Library).
    func trail(for collectionID: String, build: () -> CollectionStopTrail) -> CollectionStopTrail {
        if let cache, cache.collectionID == collectionID, Date().timeIntervalSince(cache.at) < 1 { return cache.trail }
        let trail = build()
        cache = (collectionID, Date(), trail)
        return trail
    }

    func skippedStopIDs(in collectionID: String) -> Set<String> { Set(skipped[collectionID] ?? []) }

    /// The listener pressed Next Stop while at `stopID`.
    func movedPast(_ stopID: String, in collectionID: String) {
        guard !(skipped[collectionID] ?? []).contains(stopID) else { return }
        skipped[collectionID, default: []].append(stopID)
        defaults.set(skipped, forKey: Self.skippedKey)
    }

    /// The listener went to `stopID` on the trail of `collectionID`.
    func reached(_ stopID: String, in collectionID: String) {
        guard place?.collectionID == collectionID else { return }
        save(CollectionStopTrailPlace(collectionID: collectionID, stopID: stopID))
    }


    private func save(_ new: CollectionStopTrailPlace) {
        place = new
        defaults.set(new.stored, forKey: CollectionStopTrailPlace.defaultsKey)
    }
}

/// Play the Stops on a research collection (#5872, Design "Flow" 5 and 6). The trail itself is `CollectionStopTrail`
/// (SessionKit), built from the collection's rows and the stop sets the Library already holds (`sharedMarginRows`), so
/// nothing here reads the store. Each stop is landed on through Skim's silent-stop path (`goToSilentSkimStop`), so
/// the card is the one Skim shows, with the trail's count and Next Stop. Nothing moves on by itself: a stop is a place
/// the listener goes to with Next Stop, Skim forward or the next-track press (Cole, 2026-12-07).
extension Gate1AppModel {
    /// The collection's trail, from its rows in collection order.
    func stopTrail(for row: LibraryCollectionRow) -> CollectionStopTrail {
        StopTrailState.shared.trail(for: row.collectionID) {
            CollectionStopTrail.make(
                collectionID: row.collectionID,
                entries: row.progress.entries.map { .init(itemID: $0.itemID, isFinished: $0.state == .finished) },
                rows: sharedMarginRows)
        }
    }

    /// Every start of an item asks this first (`startItem`): a start the trail didn't make ends the trail, so Play All,
    /// a row's ▶ or any other item plays as before. A queue advance into the trail's next source keeps it.
    func noteItemStartForStopTrail(id: String, trigger: VoiceoverLookupDecision.Trigger) {
        let state = StopTrailState.shared
        guard !state.isStartingFromTrail else { return }
        // A trail that already ended (at its last stop) leaves its last card's words; any later start drops them.
        guard state.isActive else { state.crossedCard = nil; return }
        if trigger == .queueAdvance, let place = state.place,
           libraryCollectionRows.first(where: { $0.collectionID == place.collectionID })?.progress.itemIDs.contains(id) == true {
            return
        }
        state.deactivate()
        state.crossedCard = nil // a stop heard again off the trail counts its own set, not the trail (audit on ddd108c)
    }

    /// Who chose the collection's stops, for "9 items · 23 stops from Claude".
    func stopTrailContributor(for row: LibraryCollectionRow) -> String {
        CollectionStopTrail.contributor(collectionItemIDs: row.progress.itemIDs, rows: sharedMarginRows) ?? "your AI"
    }

    /// The trail the listener is on, while what plays is one of its sources. Starting anything outside the collection
    /// ends it (Design "Around it"); its saved place stays for Continue the Stops.
    var activeStopTrail: CollectionStopTrail? {
        guard StopTrailState.shared.isActive, let place = StopTrailState.shared.place,
              let row = libraryCollectionRows.first(where: { $0.collectionID == place.collectionID }) else { return nil }
        let playing = snapshot.itemId ?? activeItemId
        guard row.progress.itemIDs.contains(playing) else { return nil }
        let trail = stopTrail(for: row)
        return trail.hasStops ? trail : nil
    }

    /// Whether the collection's header says Continue the Stops: its trail is under way at a stop it still has.
    func isContinuingStops(_ row: LibraryCollectionRow, trail: CollectionStopTrail) -> Bool {
        guard let place = StopTrailState.shared.place, place.collectionID == row.collectionID, let id = place.stopID,
              let stop = trail.stops.first(where: { $0.id == id }) else { return false }
        return trail.sources.first { $0.itemID == stop.itemID }?.isFinished == false
    }

    /// Play the Stops (Continue the Stops): the stop the trail reached, else the first unfinished source with stops at its
    /// first stop at or after the listener's saved place; the rest of the unfinished sources with stops are queued after it.
    func playCollectionStops(_ row: LibraryCollectionRow) {
        let trail = stopTrail(for: row)
        let resumed = isContinuingStops(row, trail: trail)
            ? StopTrailState.shared.place?.stopID.flatMap { id in trail.stops.first { $0.id == id } } : nil
        guard let first = resumed ?? trail.start() else {
            reportFailure("No stops left to play in \(row.name).")
            return
        }
        StopTrailState.shared.begin(collectionID: row.collectionID, stopID: first.id)
        PlayQueueController.update(self) { $0.playNext(contentsOf: trail.queuedItemIDs(after: first.itemID)) }
        // From the saved place even when resuming: a listener who played on past the stop they reached never moves back.
        goToTrailStop(first, in: trail, fromSavedPlace: true)
    }

    /// Next Stop on the card, Skim forward past a source's last stop, and the next-track press while on the trail.
    /// False when the trail has no stop ahead (the press then does what it does today).
    @discardableResult
    func goToNextTrailStop() -> Bool {
        guard let trail = activeStopTrail, let itemID = skimSource?.itemId ?? snapshot.itemId else { return false }
        let playhead = skimCurrentMediaTimeMs ?? 0
        // While a stop's card shows, Next Stop is the stop after that one, even if the playhead has passed a close stop.
        // An end mark's card (#6468) counts too: Skip the Rest goes past the rest of its source.
        var shown = silentMarginLanding.flatMap { landing in
            landing.isDismissed ? nil : trail.stop(id: landing.marginId)
        }
        if shown == nil, let pending = pendingImportedCommentary, crossedTrailCard(for: pending.interjection.id) != nil {
            shown = trail.stop(id: pending.interjection.id)
            dismissPendingImportedCommentary()
        }
        guard let next = shown.flatMap({ trail.next(after: $0.id) }) ?? trail.next(itemID: itemID, playhead: playhead) else { return false }
        // Moving on from an end mark is the AI's own suggestion, not a stop the listener skipped (What next?'s list).
        if shown?.isEnd != true, let here = shown ?? trail.current(itemID: itemID, playhead: playhead) {
            StopTrailState.shared.movedPast(here.id, in: trail.collectionID)
        }
        goToTrailStop(next, in: trail, fromSavedPlace: false)
        return true
    }

    /// Whether Skim forward or next-track has a trail stop ahead in another source (inside a source Skim already goes stop
    /// to stop).
    var hasTrailStopInNextSource: Bool {
        guard let trail = activeStopTrail, let itemID = skimSource?.itemId ?? snapshot.itemId else { return false }
        let playhead = skimCurrentMediaTimeMs ?? 0
        guard let next = trail.next(itemID: itemID, playhead: playhead) else { return false }
        return next.itemID != itemID
    }

    /// Skim forward's hop (`SkimBridgeHost`): only into another source; inside one, Skim already goes stop to stop.
    func skimGoToNextTrailStopInNextSource() -> Bool {
        hasTrailStopInNextSource && goToNextTrailStop()
    }

    /// The mini-player's line on the trail: "Stop 5 of 23", the stop the listener is in now.
    var stopTrailMiniPlayerLine: String? {
        guard let trail = activeStopTrail, let itemID = snapshot.itemId,
              let stop = trail.current(itemID: itemID, playhead: skimCurrentMediaTimeMs ?? 0) else { return nil }
        return trail.miniPlayerLine(for: stop)
    }

    /// Now's line under the title on the trail: "Chip export controls · source 2 of 9" (Design mockup 5).
    var stopTrailSourceLine: String? {
        guard let trail = activeStopTrail,
              let row = libraryCollectionRows.first(where: { $0.collectionID == trail.collectionID }) else { return nil }
        return trail.sourceLine(collectionName: row.name, itemID: snapshot.itemId ?? activeItemId)
    }

    /// A stop cue rose for `stopID` in play. On the active trail it counts as reached (Continue the Stops' place, the end
    /// at the last stop) and its card takes the trail's count and Next Stop.
    func noteStopTrailCrossing(_ stopID: String) {
        let card = stopTrailCard(forStop: stopID)
        StopTrailState.shared.crossedCard = card.map { (stopID, $0.position, $0.next) }
    }

    /// The trail's words for the card of `stopID` when it was crossed on the trail, else nil.
    func crossedTrailCard(for stopID: String) -> (position: String?, next: String?)? {
        guard let card = StopTrailState.shared.crossedCard, card.stopID == stopID else { return nil }
        return (card.position, card.next)
    }

    /// A source the queue started on the trail (the one before it ended) opens at its first stop (Design "Flow" 6).
    func landOnFirstTrailStop(ifOnTrailFor itemID: String) {
        guard let trail = activeStopTrail, let stop = trail.firstStop(in: itemID) else { return }
        goToTrailStop(stop, in: trail, fromSavedPlace: true)
    }

    /// The card's count and Next Stop for a stop the listener landed on, when it is on the active trail.
    func stopTrailCard(forStop stopID: String) -> (position: String?, next: String?)? {
        guard let trail = activeStopTrail, let stop = trail.stop(id: stopID) else { return nil }
        // An end mark (#6468) is no stop the trail reached: Continue the Stops resumes from the last real one.
        if stop.isEnd { return (trail.cardPosition(for: stop), trail.nextTitle(for: stop)) }
        StopTrailState.shared.reached(stopID, in: trail.collectionID)
        let card = (trail.cardPosition(for: stop), trail.nextTitle(for: stop))
        // The trail ends at its last stop (Design "Around it"): the source plays on as an ordinary listen.
        if trail.isLast(stopID) { StopTrailState.shared.deactivate() }
        return card
    }

    /// Opens `stop`'s source when another is playing, then lands on the stop the way Skim does. `fromSavedPlace`: a source
    /// part-heard past `stop` never moves back; it goes to the source's first stop at or after where it resumed, else on to
    /// the next source's first stop.
    private func goToTrailStop(_ stop: CollectionStopTrail.Stop, in trail: CollectionStopTrail, fromSavedPlace: Bool) {
        var target = stop
        for _ in 0..<trail.sources.count {
            if snapshot.itemId != target.itemID {
                StopTrailState.shared.isStartingFromTrail = true
                let heldTarget = target // a later pass's source, not `stop`'s: the answer must not start the first one again
                let held = startItemOrHoldForTerms(id: target.itemID, thenAtPlace: { model, _ in
                    PlayQueueController.update(model) { $0.remove(heldTarget.itemID) }
                    model.goToTrailStop(heldTarget, in: trail, fromSavedPlace: fromSavedPlace) // the item is open now: no second start
                }).heldForTerms
                StopTrailState.shared.isStartingFromTrail = false
                if held { return } // the Terms sheet keeps the tap (#6762)
                guard snapshot.itemId == target.itemID else { return } // refused (offline, recording): its own words say why
                PlayQueueController.update(self) { $0.remove(target.itemID) }
            }
            guard fromSavedPlace, let playhead = skimCurrentMediaTimeMs, playhead > target.position else { break }
            if let ahead = trail.sources.first(where: { $0.itemID == target.itemID })?.stops
                .first(where: { $0.position + (target.usesTextPositions ? CollectionStopTrail.slackCharacters : CollectionStopTrail.slackMs) >= playhead }) {
                target = ahead
                break
            }
            guard let next = trail.firstStop(after: target.itemID) else { return }
            target = next
        }
        StopTrailState.shared.reached(target.id, in: trail.collectionID)
        goToSilentSkimStop(SkimStop(kind: .margin, id: target.id, position: target.position, isSilent: true), itemId: target.itemID)
        // The landing needs the source's own clock; a source still opening is moved there plainly, and plays on.
        if silentMarginLanding?.marginId != target.id {
            _ = target.usesTextPositions ? seekText(toCharOffset: target.position) : seekMedia(toMediaTimeMs: target.position)
        }
    }
}
