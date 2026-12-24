import AVFoundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence
import SessionKitSharing
import SwiftUI

/// The weekly Listen Back (#5630): a short episode of the listener's own standout Margins, made on the phone, heard in the
/// ordinary Now Playing and moved with Skim.
///
/// This coordinator owns the card's state, preparing the episode (`ListenBackPlanner` picks, `ListenBackRenderer`
/// renders, the store saves the week's item), staleness, and the thoughts saved while hearing it, which go to the source
/// at the Margin being heard (`SessionEngine.marginRedirect`). The model only calls it: once when an engine is installed,
/// and once per snapshot from the player's run loop.
@MainActor
final class ListenBackWeek: ObservableObject {
    static let shared = ListenBackWeek()

    enum CardState: Equatable {
        /// Under 3 Margins, or all on one day: no card.
        case hidden
        case ready(chosen: Int, total: Int, sources: Int, minutes: Int)
        /// "Getting it ready…" with Stop: the listener tapped ▶ before the episode was ready, and it plays once it is.
        /// An episode made in the background, unasked, shows as Ready (Design's card states; audit on 2e6bc4c, finding 5).
        case preparing
        case playing(number: Int, count: Int, minutesLeft: Int)
        case paused(number: Int, count: Int)
        case heard(weekday: String, count: Int)
        case failed(reason: String)
    }

    @Published private(set) var card: CardState = .hidden
    /// The week's first three sources, for the card's covers.
    @Published private(set) var coverItemIds: [String] = []
    /// The Margin the latest thought answered, for "✓ Thought saved" until the next Margin plays.
    @Published private(set) var thoughtAnswering: String?
    @Published private(set) var history = ListenBackHistory()

    private var historyLoaded = false
    private var prepareTask: Task<Void, Never>?
    /// The detached render itself: cancelling `prepareTask` doesn't reach it, so Stop and a new prepare cancel this too.
    private var renderWork: Task<Outcome, Never>?
    /// The week whose rendered file was looked for off the main thread and found missing (#6308), and the week a look
    /// has started for, so a refresh starts one look per week.
    private var missingFileItemId: String?
    private var fileLookItemId: String?
    private var savedPausedAtMs: Int?
    private var playWhenReady = false
    /// The Ready card for the episode being made in the background, counted before it is rendered, so the card reads
    /// Ready with the new counts while it is made (Design: "the card shows Ready with new counts, and a new episode is
    /// prepared").
    private var readyWhileMaking: CardState?
    /// Which `prepare` is the newest: a run another `prepare` replaced never adopts its week over the newer one's.
    private var prepareGeneration = 0
    /// The player's Margins tab count for the week's source, kept while its inputs are unchanged: the player reads it on
    /// every clock tick.
    private var friendCountCache: (key: String, friends: FriendMargins)?
    /// Own Margins in the current episode, by id: a thought copies the place of one of them.
    private var planned: [String: Interjection] = [:]
    /// The model the engine redirect was installed for: a resume caught in `observe` remakes the week through it.
    private weak var model: Gate1AppModel?
    /// Where a remade paused week picks up once its new session plays (Design: "remade from its next Margin on").
    private var pendingSeekMs: Int?
    /// The week was playing at the last snapshot, so a resume (from anywhere: the card, Now Playing, the mini-player,
    /// the Lock Screen) is seen as it happens.
    private var wasActive = false
    /// The rest of the week, made while its opening plays (#6498): the task that waits for it, and the render itself.
    private var restTask: Task<Void, Never>?
    private var restWork: Task<RestOutcome, Never>?
    /// The opening file the player may hold, until the player has moved onto the whole week (or the week left it).
    private var opening: ListenBackRenderer.Rendered?
    /// The week started from its opening and not yet moved onto the whole week (#6498): the opening's silence and its
    /// file's end are not the week's end, so Now Playing doesn't show "That's your week" there.
    var isOpeningInPlayer: Bool { opening != nil }
    /// The whole week, made and saved, until the player reaches a silence to move onto it.
    private var madeRest: Item?
    /// The opening stopped short of the whole week: its file ran out (two minutes of silence and still no rest), and it
    /// plays on once the rest is in; or the rest failed, which stops the silence (Design update on #6498, 2026-12-19).
    private var heldForRest = false
    /// Why the rest wasn't made, shown once the opening has played out.
    private var restFailure: String?
    /// Moves the player from the opening onto the whole week at a silence (`ListenBackOpening.handover`).
    private var openingWatch: Task<Void, Never>?
    /// Time asked of iOS to finish the rest with the phone locked (`beginRestBackgroundTime`).
    private var restBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    /// Where the last snapshot of this week's file stood, when, and whether it was playing at what speed, so a Margin goes
    /// by only when playing moves on from its chapter, never on a drag or a skip (#6353, audits on 6ebb5d4 and c43fab8).
    /// Tied to the file it was read on.
    private var lastHeard: (madeAt: Date, ms: Int, at: Date, playing: Bool, rate: Double)?

    var episode: ListenBackHistory.Episode? { history.episode }

    func isWeek(itemId: String?) -> Bool {
        guard let itemId, let episode else { return false }
        return episode.itemId == itemId
    }

    // MARK: The card

    /// The Margins tab appeared, or its Margins changed: read the history once, then work out the card. A missing or stale
    /// episode is not made here: the card offers the week it would make, and ▶ makes it, its lines in the listener's
    /// chosen voice (Cole, 2026-12-16: "Phonon, made after you tap Play"), so nothing runs the voice model unasked.
    func refresh(model: Gate1AppModel) {
        guard historyLoaded else {
            guard let support = try? model.applicationSupportDirectory() else { return }
            let folder = ListenBackItem.folder(applicationSupport: support)
            Task { [weak self, weak model] in
                let loaded = await Task.detached(priority: .utility) { ListenBackHistory.load(from: folder) }.value
                guard let self, let model else { return }
                if !self.historyLoaded { self.history = loaded; self.historyLoaded = true }
                model.hangTelemetry.labels.scoped("listenBack.refresh") { self.refresh(model: model) }
            }
            return
        }
        let own = Self.ownMargins(model)
        guard ListenBackPlanner.isEligible(createdAt: own.map { $0.countedAt }, now: Date()) || episodeIsUnderWay(model) else {
            if prepareTask == nil { card = .hidden }
            return
        }
        if prepareTask != nil { return } // being made: Ready, or "Getting it ready…" after a tap
        // The opening plays while the rest is made (#6498): the card follows the player (`observe`) until the whole week
        // is in it.
        if opening != nil { return }
        if let episode {
            lookForRenderedFile(episode, model: model)
            var freshness = verdict(for: episode, model: model)
            // A week whose file is gone can't play (#6308): offered again, to be made on ▶, unless the last make failed (the
            // failed card's tap tries again). A heard week keeps its card and is remade by Play again, since a remake leaves
            // out the Margins heard and may find nothing left to make.
            if freshness == .fresh, episode.heardAt == nil, !isPlayingNow(model), !hasRenderedFile(episode) {
                if case .failed = card { return }
                freshness = .remakeBeforePlaying
            }
            // Only its opening was made, and the rest was cut off (a quit, a Stop, a failure): made again on ▶, from the
            // Margin it was paused in (#6498).
            if freshness == .fresh, episode.isOpeningOnly, !isPlayingNow(model) {
                if case .failed = card { return }
                freshness = .remakeBeforePlaying
            }
            switch freshness {
            case .fresh:
                updateCovers(episode, model: model)
                card = state(for: episode, model: model)
                return
            case .newerWeek where episodeIsUnderWay(model), .remakeBeforePlaying where isPlayingNow(model):
                // A week under way is kept until it ends or turns 7 days old. A deleted or edited Margin, or a hidden
                // sender, remakes it before it plays again (Design), but never while it plays: that would take the file
                // from under the listener. A resume is caught in `observe`.
                updateCovers(episode, model: model)
                card = state(for: episode, model: model)
                return
            case .newerWeek, .remakeBeforePlaying:
                // Paused in the player and stale (audit on 453135c): the old file leaves the player first, so no play
                // control can resume it, and ▶ remakes it from its next Margin.
                if isLoadedInPlayer(model) {
                    // A thought being recorded on it holds the week in the player; the next refresh offers the remake.
                    guard !model.recordingNavigationIsLocked else { return }
                    model.dismissMiniPlayer()
                }
            }
        }
        offerUnmadeWeek(model: model)
    }

    /// Ready on the card with the counts the week would have, planned from what the Margins say; ▶ makes it (`play`, whose
    /// `.ready` makes any week that isn't fresh and on the phone). Hidden when there is nothing to make.
    ///
    /// A paused week reads "Paused · Margin k of n" only when ▶'s remake will pick it up there: the same week (`weekStart`
    /// moves every day) with a Margin still to hear in it. Card and `make` ask the one `Episode.resumeIndex`, so they
    /// can't disagree; otherwise ▶ makes the week from its top and the card offers it as Ready (audits on f529a08,
    /// c9a17c7 and ee9e97a).
    ///
    /// A failed make keeps its card and its reason ("Needs 40 MB free"); its tap tries again (audit on c9a17c7).
    ///
    /// Runs on every refresh, so it touches no file: the offer is planned from what the Margins say (`lookUpFiles: false`),
    /// and the recordings, leveled copies and episode files are found when ▶ makes the week (audit on f529a08).
    private func offerUnmadeWeek(model: Gate1AppModel) {
        if case .failed = card { return }
        let candidates = inputs(model: model, lookUpFiles: false).candidates
        guard let plan = ListenBackPlanner.plan(
            candidates: candidates, now: Date(), heardMarginIds: history.heardMarginIds, sortedMarginIds: sortedMarginIds) else {
            card = .hidden
            return
        }
        // The same decision `make` takes when ▶ remakes it (`Episode.resumeIndex`): Paused at the Margin it will pick up
        // at, counted in the week it will make; Ready when it will start from the top.
        if plan.sortedLeftOut == 0, let index = history.episode?.resumeIndex(inRemakeFor: plan.weekStart, marginIds: plan.marginIds) {
            card = .paused(number: index + 1, count: plan.marginIds.count)
            return
        }
        card = Self.readyCard(plan)
    }

    /// A friend's Margin's key in the week: its layer and id, since packet-scoped ids repeat across packets.
    static func friendKey(_ row: SharedMarginRow) -> String { "\(row.layer.id)/\(row.interjection.id)" }

    /// The own Margin row behind a key of the week (`ListenBackItem.marginKey`).
    static func row(_ key: String, in model: Gate1AppModel) -> MarginRow? {
        model.marginRows.first { ListenBackItem.marginKey($0.interjection) == key }
    }

    private func updateCovers(_ episode: ListenBackHistory.Episode, model: Gate1AppModel) {
        let itemOf = Dictionary(model.marginRows.map { (ListenBackItem.marginKey($0.interjection), $0.interjection.itemId) },
                                uniquingKeysWith: { first, _ in first })
        var covers: [String] = []
        for id in episode.marginIds {
            if let item = itemOf[id], !covers.contains(item) { covers.append(item) }
        }
        coverItemIds = Array(covers.prefix(3))
    }

    /// ▶ on the card: plays, resumes, plays again, or waits for the episode being made.
    func play(model: Gate1AppModel) {
        switch card {
        case .hidden:
            return
        case .preparing:
            playWhenReady = true
        case .failed:
            // A week held at the end of its opening when its rest failed (#6498) leaves the player first, as a stale
            // paused week does, so its old file can't play on.
            if isLoadedInPlayer(model), !isPlayingNow(model), !model.recordingNavigationIsLocked { model.dismissMiniPlayer() }
            prepare(model: model, requested: true)
        case .ready:
            if prepareTask != nil {
                // Ready on the card while it is made in the background: now it was asked for.
                playWhenReady = true
                card = .preparing
                return
            }
            guard let episode, verdict(for: episode, model: model) == .fresh, hasRenderedFile(episode),
                  !episode.isOpeningOnly || opening != nil else {
                return prepare(model: model, requested: true)
            }
            model.noteItemStartForStopTrail(id: episode.itemId, trigger: .play) // ends Play the Stops (#5872)
            model.startNewSession(id: episode.itemId)
        case .paused, .playing:
            guard let episode else { return }
            // Its file gone (#6308): made again, as a stale week is.
            if !isPlayingNow(model), !model.recordingNavigationIsLocked, !hasRenderedFile(episode) {
                if isLoadedInPlayer(model) { model.dismissMiniPlayer() }
                return prepare(model: model, requested: true)
            }
            // Only its opening is on the phone and nothing is making the rest (#6498): made again, as a stale week is.
            if !isPlayingNow(model), !model.recordingNavigationIsLocked, episode.isOpeningOnly, opening == nil {
                if isLoadedInPlayer(model) { model.dismissMiniPlayer() }
                return prepare(model: model, requested: true)
            }
            // Re-check before resuming: a Margin deleted or edited, or a sender hidden, since the card was drawn makes
            // the paused week stale, and its file would still play what was taken out (Design; audit on 2e6bc4c).
            if !isPlayingNow(model), !model.recordingNavigationIsLocked, verdict(for: episode, model: model) != .fresh {
                if isLoadedInPlayer(model) { model.dismissMiniPlayer() }
                return prepare(model: model, requested: true)
            }
            start(episode, model: model)
        case .heard:
            guard let episode else { return }
            if !hasRenderedFile(episode) { // #6308
                guard !model.recordingNavigationIsLocked else { return }
                if isLoadedInPlayer(model) { model.dismissMiniPlayer() }
                return prepare(model: model, requested: true)
            }
            // Play again starts at the top, and is a listen like the first: paused, the card reads "Paused · Margin k" and
            // resumes there (audit on bf1e0e2). Its Margins stay in the heard set.
            history.episode?.heardAt = nil
            history.episode?.pausedAtMs = nil
            savedPausedAtMs = nil
            saveHistory()
            model.noteItemStartForStopTrail(id: episode.itemId, trigger: .play) // ends Play the Stops (#5872)
            model.startNewSession(id: episode.itemId)
        }
    }

    /// Stop on "Getting it ready…": the partial file is discarded.
    func stopPreparing(model: Gate1AppModel) {
        prepareTask?.cancel()
        renderWork?.cancel()
        prepareTask = nil
        renderWork = nil
        playWhenReady = false
        // In the opening: Stop drops the rest too, and ▶ makes the week again from its next Margin. A player in the
        // opening's silence with no rest to move onto stops there, rather than playing silence to the file's end (#6498).
        if let opening {
            if madeRest == nil, isLoadedInPlayer(model), model.snapshot.status.isPlaybackActive,
               let end = opening.openingEndMs, (model.snapshot.currentMediaTimeMs ?? 0) >= end {
                model.pause()
            }
            stopRest(model: model)
        }
        // Back to Ready: a ▶ then makes it again (`play` remakes a stale week rather than playing the old file).
        card = readyWhileMaking ?? episode.map { state(for: $0, model: model) } ?? .hidden
    }

    /// A week started and not finished. A paused week counts only until it turns 7 days old (Design: "kept until it
    /// ends or turns 7 days old"); the week loaded in the player always counts, so nothing is purged from under it.
    private func episodeIsUnderWay(_ model: Gate1AppModel) -> Bool {
        // First, so a heard week played again is never purged from under the player either.
        if isLoadedInPlayer(model) { return true }
        guard let episode, episode.heardAt == nil else { return false }
        let young = Date().timeIntervalSince(episode.madeAt) < ListenBackStaleness.maxAge
        return young && (episode.pausedAtMs ?? 0) > 0
    }

    /// The week plays now. Only then is a stale week kept as it is (audit on 453135c, finding 1).
    private func isPlayingNow(_ model: Gate1AppModel) -> Bool {
        isLoadedInPlayer(model) && model.snapshot.status.isPlaybackActive
    }

    /// Resumes the week where it was left. A remade week has no session yet, so it starts new and then moves to the
    /// place its card names (`observe` does it once it plays).
    private func start(_ episode: ListenBackHistory.Episode, model: Gate1AppModel) {
        let at = episode.heardAt == nil ? (episode.pausedAtMs ?? 0) : 0
        pendingSeekMs = nil
        // A week left in its opening's silence: its saved session goes back to the cap before it resumes (#6498).
        if !episode.isOpeningOnly, opening == nil { pullBackToResumeCap(model: model) }
        if case .startNew? = model.startItem(id: episode.itemId), at > 0 { pendingSeekMs = at }
    }

    /// Whether the week's rendered file is on the phone (#6308), as last found off the main thread. True until a look has
    /// found it missing, so a look that hasn't finished, or a folder that can't be named, never remakes a week that plays.
    private func hasRenderedFile(_ episode: ListenBackHistory.Episode) -> Bool {
        missingFileItemId != episode.itemId
    }

    /// Looks for the week's file off the main thread, once per week; when it is gone, refreshes so the week is remade.
    private func lookForRenderedFile(_ episode: ListenBackHistory.Episode, model: Gate1AppModel) {
        guard fileLookItemId != episode.itemId else { return }
        fileLookItemId = episode.itemId
        let itemId = episode.itemId
        Task { [weak self, weak model] in
            let present = await Task.detached(priority: .utility) { () -> Bool in
                guard let folder = Self.folder() else { return true }
                return ListenBackItem.hasRenderedFile(itemId: itemId, in: folder)
            }.value
            guard !present, let self, let model, self.episode?.itemId == itemId, self.fileLookItemId == itemId else { return }
            self.missingFileItemId = itemId
            model.hangTelemetry.labels.scoped("listenBack.refresh") { self.refresh(model: model) }
        }
    }

    /// The week is the item in the player, playing or paused there.
    private func isLoadedInPlayer(_ model: Gate1AppModel) -> Bool {
        guard let episode else { return false }
        return model.snapshot.itemId == episode.itemId
    }

    private func verdict(for episode: ListenBackHistory.Episode, model: Gate1AppModel) -> ListenBackStaleness.Verdict {
        ListenBackStaleness.verdict(
            episode: episode, ownMargins: Self.ownMargins(model),
            visibleSharedIds: Set(model.sharedMarginRows.map(Self.friendKey)), now: Date())
    }

    private func state(for episode: ListenBackHistory.Episode, model: Gate1AppModel) -> CardState {
        let count = episode.marginIds.count
        if isWeek(itemId: model.snapshot.itemId), model.snapshot.status.isPlaybackActive {
            let at = model.snapshot.currentMediaTimeMs ?? 0
            let left = max(0, episode.durationMs - at)
            return .playing(number: episode.marginNumber(atMs: at), count: count, minutesLeft: Int((Double(left) / 60_000).rounded(.up)))
        }
        if let heard = episode.heardAt {
            let weekday = DateFormatter()
            weekday.setLocalizedDateFormatFromTemplate("EEEE")
            return .heard(weekday: weekday.string(from: heard), count: count)
        }
        if let at = episode.pausedAtMs, at > 0 {
            return .paused(number: episode.marginNumber(atMs: at), count: count)
        }
        return .ready(chosen: count, total: episode.weekTotal, sources: episode.sourceCount,
                      minutes: max(1, Int((Double(episode.durationMs) / 60_000).rounded(.up))))
    }

    private static func readyCard(_ plan: ListenBackPlan) -> CardState {
        .ready(chosen: plan.stops.count, total: plan.weekTotal, sources: plan.sourceCount,
               minutes: max(1, Int((Double(plan.estimatedMs) / 60_000).rounded(.up))))
    }

    // MARK: Following the player

    /// Called with every snapshot (`PlayerRunController`): keeps the paused place, marks the week heard at its end, and
    /// moves the card's line along.
    func observe(snapshot: SessionSnapshot) {
        guard var episode, isWeek(itemId: snapshot.itemId) else {
            wasActive = false
            return
        }
        let active = snapshot.status.isPlaybackActive
        let resumed = active && !wasActive
        wasActive = active
        if let seek = pendingSeekMs {
            // A remade paused week: its new session starts at the top; once it plays, it moves to the paused Margin. The
            // place isn't kept before that, or the card would read Margin 1.
            guard active else { return }
            pendingSeekMs = nil
            let weekId = episode.itemId
            Task { @MainActor [weak model] in
                // Only the week it was meant for: a quick switch to another item drops it.
                guard let model, model.snapshot.itemId == weekId else { return }
                model.hangTelemetry.labels.scoped("listenBack.resumeAt") { _ = model.seekMedia(toMediaTimeMs: seek) }
            }
            return
        }
        // A week left in its opening's silence never comes back past its cap, from any control (#6498): the first time
        // the whole week is in the player, playing or paused, a place past the cap (a session not pulled back: a failed
        // move, a relaunch, the Library or Now Playing) goes back to it. The cap is done at that first look, so any
        // later move (Next, a seek while paused) is the listener's own (audit on 1567d9e).
        if episode.resumeCap != nil, opening == nil, !episode.isOpeningOnly, snapshot.currentMediaTimeMs != nil {
            let seek = episode.settleResumeCap(placeMs: snapshot.currentMediaTimeMs)
            history.episode?.resumeCap = nil
            saveHistory()
            if let seek {
                let weekId = episode.itemId
                Task { @MainActor [weak model] in
                    guard let model, model.snapshot.itemId == weekId else { return }
                    model.hangTelemetry.labels.scoped("listenBack.resumeCap") { _ = model.seekMedia(toMediaTimeMs: seek) }
                }
                return
            }
        }
        // The listener played on by their own hand while it was held: it is no longer held (#6498).
        if heldForRest, active { heldForRest = false }
        if resumed, let model, prepareTask == nil, !model.recordingNavigationIsLocked,
           verdict(for: episode, model: model) == .remakeBeforePlaying || (episode.isOpeningOnly && opening == nil) {
            // Resumed from a control that never reaches `play` (the mini-player, Now Playing, the Lock Screen) after a
            // Margin was deleted or edited, or a sender hidden: the old file must not play on (audit on 453135c).
            model.hangTelemetry.labels.scoped("listenBack.remakeOnResume") {
                model.dismissMiniPlayer()
                prepare(model: model, requested: true)
            }
            return
        }
        var changed = episode
        // Every Margin that has gone by is sorted (#6353): kept if Keep was tapped, let go otherwise. Only the whole week's
        // end sorts the Margins after the playhead: an opening's end, or an opening whose rest was cut off, is not the
        // week's end (#6498), so only the Margins it played past go by.
        let weekEnded = snapshot.phase == .finished && !episode.isOpeningOnly && opening == nil
        let playheadMs = snapshot.currentMediaTimeMs ?? 0
        let now = Date()
        let last = lastHeard?.madeAt == episode.madeAt ? lastHeard : nil
        lastHeard = (episode.madeAt, playheadMs, now, active, snapshot.playbackRate)
        let playable = ListenBackSort.playableMs(elapsed: last.map { now.timeIntervalSince($0.at) } ?? 0, wasPlaying: last?.playing ?? false,
                                                 rate: max(last?.rate ?? 1, snapshot.playbackRate))
        // In the opening's silence, only what the opening played counts as gone by (#6498).
        let passedToMs = opening.flatMap(\.openingEndMs).map { min(playheadMs, $0) } ?? playheadMs
        pass(episode.passedMarginIds(fromMs: last?.ms, toMs: passedToMs, ended: weekEnded, playableMs: playable), save: !weekEnded)
        if let opening, snapshot.phase == .finished || heldForRest || playheadMs >= opening.openingEndMs ?? Int.max {
            // The opening is in the silence after its ending pause, played to its end, or was stopped there because the
            // rest failed: not the week's end (#6498). The card says it is getting the rest ready, or why it couldn't.
            card = restFailure.map { .failed(reason: $0) } ?? .preparing
            // Kept where the whole week goes on, never the place in the silence, which is past Margin 2's start
            // (audit on 68531f0).
            if let live = snapshot.currentMediaTimeMs, live > 0 {
                let at = ListenBackOpening.keptPlaceMs(playheadMs: live, openingEndMs: opening.openingEndMs,
                                                       quietRangesMs: opening.quietRangesMs)
                let cap = ListenBackOpening.resumeCap(playheadMs: live, sessionId: snapshot.sessionId,
                                                      openingEndMs: opening.openingEndMs, quietRangesMs: opening.quietRangesMs)
                var save = false
                if abs((episode.pausedAtMs ?? 0) - at) >= 1_000 || (episode.pausedAtMs ?? 0) > at {
                    history.episode?.pausedAtMs = at
                    save = true
                }
                if let cap, cap.ms != episode.resumeCap?.ms || (cap.sessionId != nil && cap.sessionId != episode.resumeCap?.sessionId) {
                    history.episode?.resumeCap = cap
                    save = true
                }
                if save { saveHistory() }
            }
            return
        }
        if snapshot.phase == .finished {
            // Only the opening was heard (its rest cut off): not the week (#6498).
            if episode.heardAt == nil, !episode.isOpeningOnly {
                history.markHeard(at: Date())
                history.episode?.pausedAtMs = nil
                saveHistory()
            }
            changed = history.episode ?? episode
        } else if let at = snapshot.currentMediaTimeMs, at > 0 {
            if let answered = thoughtAnswering, ListenBackThought.answeredMarginId(chapters: episode.chapters, playheadMs: at) != answered {
                thoughtAnswering = nil // "✓ Thought saved" stays until the next Margin
            }
            if abs((episode.pausedAtMs ?? 0) - at) >= 1_000 {
                changed.pausedAtMs = at
                history.episode = changed
            }
            // The place goes to disk when the week stops, and every 15 s while it plays, so a relaunch finds it paused.
            if !snapshot.status.isPlaybackActive || abs((savedPausedAtMs ?? 0) - at) >= 15_000, savedPausedAtMs != changed.pausedAtMs {
                savedPausedAtMs = changed.pausedAtMs
                saveHistory()
            }
        }
        let count = changed.marginIds.count
        let at = snapshot.currentMediaTimeMs ?? 0
        if changed.heardAt != nil, snapshot.phase == .finished {
            let weekday = DateFormatter()
            weekday.setLocalizedDateFormatFromTemplate("EEEE")
            card = .heard(weekday: weekday.string(from: changed.heardAt ?? Date()), count: count)
        } else if snapshot.status.isPlaybackActive {
            let left = max(0, changed.durationMs - at)
            card = .playing(number: changed.marginNumber(atMs: at), count: count, minutesLeft: Int((Double(left) / 60_000).rounded(.up)))
        } else if at > 0 {
            card = .paused(number: changed.marginNumber(atMs: at), count: count)
        }
    }

    // MARK: The source now playing

    /// While the week is the open item: your own Margin being heard, or the last one once the week has ended. The
    /// player's Margins pane, Export and Share act on its source (Design: "Margins: the Margins list of the source now
    /// playing"; Default taken 14, so no sharing control is hidden). Nil for any other item, or a Margin since deleted.
    func actingRow(model: Gate1AppModel) -> MarginRow? {
        guard let episode, isWeek(itemId: model.selectedItem.id) else { return nil }
        let inPlayer = isWeek(itemId: model.snapshot.itemId)
        let at = inPlayer ? (model.snapshot.currentMediaTimeMs ?? 0) : (episode.pausedAtMs ?? 0)
        let ended = inPlayer ? model.snapshot.phase == .finished : (episode.heardAt != nil && (episode.pausedAtMs ?? 0) == 0)
        return episode.actingMarginId(atMs: at, ended: ended).flatMap { Self.row($0, in: model) }
    }

    /// Share on the player while the week is open: the Share Margins sheet of the source now playing, on its review with
    /// only the Margin being heard picked, so it goes to a friend in one tap. False when the week isn't the open item, so
    /// the player's own Share runs.
    func openShare(model: Gate1AppModel) -> Bool {
        guard isWeek(itemId: model.selectedItem.id) else { return false }
        guard let row = actingRow(model: model) else {
            model.reportFailure("This Margin is no longer in your Library.")
            return true
        }
        let margin = row.interjection
        model.openMarginItemExport(itemID: margin.itemId, entry: .reviewDefaults)
        guard model.isSharingInterjectionsPresented else {
            // Refused (nothing on the source can be sent) after the source was loaded: the player shows the week again.
            shareSheetClosed(model: model)
            return true
        }
        // Only the Margin being heard, when the sheet lists it; otherwise the source's usual picks stand.
        if model.sharingState.drafts.contains(where: { Self.same($0.interjection, margin) }) {
            for index in model.sharingState.drafts.indices {
                model.sharingState.drafts[index].isIncluded = Self.same(model.sharingState.drafts[index].interjection, margin)
            }
            model.sharingState.draftFilter = .all // a starred-only list could hide it
        }
        return true
    }

    /// Export on the player while the week is open: the source's Export screen on the listen that holds the Margin being
    /// heard. Back returns to the week. False when the week isn't the open item.
    func openExport(model: Gate1AppModel) -> Bool {
        guard isWeek(itemId: model.selectedItem.id) else { return false }
        guard let row = actingRow(model: model), let store = model.store else {
            model.reportFailure("This Margin is no longer in your Library.")
            return true
        }
        guard !model.rejectNavigationOrSessionMutationWhileRecording("open_export") else { return true }
        do {
            model.selectedItem = try model.loadItemDetail(id: row.interjection.itemId, store: store)
        } catch {
            model.reportFailure(error, context: "Open export failed")
            return true
        }
        model.openExport(sessionId: row.interjection.sessionId)
        if model.screen == .export { model.exportReturnsToPlayback = true }
        return true
    }

    /// The Share sheet opened on a source has closed over the week's player: the player shows the week again
    /// (`openPlayback` puts the playing item back). Export's Back does the same through `returnFromExportToPlayback`.
    func shareSheetClosed(model: Gate1AppModel) {
        guard model.screen == .playback, isWeek(itemId: model.snapshot.itemId), !isWeek(itemId: model.selectedItem.id) else { return }
        model.openPlayback()
    }

    /// The Margins tab's count while the week is open: the friends' Margins on the source now playing, as that source
    /// counts them. Nil for any other item.
    func friendMargins(model: Gate1AppModel) -> FriendMargins? {
        guard let source = actingRow(model: model)?.interjection.itemId else { return nil }
        // Hiding a sender or deleting a packet takes its rows out of the published list, so the counts key it.
        let key = "\(source)|\(model.marginRows.count)|\(model.sharedMarginRows.count)"
        if let cached = friendCountCache, cached.key == key { return cached.friends }
        let friends = MarginsTabList.friendMargins(MarginsTabSource(model: model, itemId: source).rows)
        friendCountCache = (key, friends)
        return friends
    }

    private static func same(_ a: Interjection, _ b: Interjection) -> Bool { a.sessionId == b.sessionId && a.id == b.id }

    // MARK: Thoughts

    /// Hands the engine the redirect that saves a Margin made on the week as a thought on its source. Called whenever the
    /// model installs an engine.
    func install(on engine: SessionEngine, model: Gate1AppModel) {
        loadHistoryIfNeeded()
        self.model = model
        engine.marginRedirect = { [weak self, weak model] draft in
            MainActor.assumeIsolated { self?.thought(for: draft, model: model) }
        }
    }

    /// The thought to store for a Margin recovered at launch from a recording cut short on the week (an app kill while
    /// recording): as Save would have stored it, on the source, never on the hidden week item. Nothing is shown as just
    /// answered, since the listener isn't hearing the week now.
    func recoveredThought(for draft: Interjection, model: Gate1AppModel) -> Interjection? {
        thought(for: draft, model: model, showsAnswered: false)
    }

    /// The thought to store for a Margin taken on the Watch, or a Lock Screen Mark, while the week played: on the source
    /// at the Margin being heard, as Save would have stored it (audit on bf1e0e2).
    func placedThought(for draft: Interjection, model: Gate1AppModel) -> Interjection? {
        thought(for: draft, model: model)
    }

    /// The thought to save for `draft`, a Margin as the engine would save it on the week; nil for any other item.
    private func thought(for draft: Interjection, model: Gate1AppModel?, showsAnswered: Bool = true) -> Interjection? {
        guard ListenBackItem.isListenBack(itemId: draft.itemId) else { return nil }
        if !historyLoaded, let folder = Self.folder() {
            // A Margin made on the week before the history was read (a relaunch straight into the week): read it now, a
            // small file, rather than leave the thought on the week.
            history = ListenBackHistory.load(from: folder)
            historyLoaded = true
        }
        guard let episode, episode.itemId == draft.itemId,
              let answeredId = ListenBackThought.answeredMarginId(chapters: episode.chapters, playheadMs: draft.anchor.mediaTimeMs ?? 0),
              let answered = answeredMargin(answeredId, episode: episode, model: model) else { return nil }
        let thought = ListenBackThought.make(
            answering: answered, captureId: UUID().uuidString.lowercased(), kind: draft.captureKind == .written ? .written : .audio,
            audioPath: draft.audioPath, text: draft.displayText, now: Date())
        history.episode?.thoughtIds.append(ListenBackItem.marginKey(thought))
        if showsAnswered { thoughtAnswering = answeredId }
        saveHistory()
        model?.refreshMarginRowsInBackground(forItem: answered.itemId)
        return thought
    }

    private func answeredMargin(_ key: String, episode: ListenBackHistory.Episode, model: Gate1AppModel?) -> Interjection? {
        if let margin = planned[key] { return margin }
        if let model, let row = Self.row(key, in: model) { return row.interjection }
        // After a relaunch, before the Margins tab has read every Margin: the key names the session.
        guard let slash = key.firstIndex(of: "/") else { return nil }
        let sessionId = String(key[..<slash]), id = String(key[key.index(after: slash)...])
        return try? model?.store?.loadInterjection(id: id, sessionId: sessionId)
    }

    /// Thoughts saved while hearing this week, newest last, for the end of the week on Now Playing.
    func thoughts(model: Gate1AppModel) -> [MarginRow] {
        guard let ids = episode?.thoughtIds, !ids.isEmpty else { return [] }
        let wanted = Set(ids)
        return model.marginRows.filter { wanted.contains(ListenBackItem.marginKey($0.interjection)) }.sorted { $0.interjection.createdAt < $1.interjection.createdAt }
    }

    // MARK: Sorting on a walk (#6353)

    /// Margins kept or gone by in the last two weeks: a week made now leaves them out.
    private var sortedMarginIds: Set<String> {
        var sort = history.sort ?? ListenBackSort()
        sort.prune(now: Date())
        return sort.sortedIds
    }

    func isKept(_ row: MarginRow) -> Bool { history.sort?.isKept(ListenBackItem.marginKey(row.interjection)) ?? false }

    /// Keep, on the Margin being heard; a second tap takes it back.
    func toggleKeep(_ row: MarginRow) {
        var sort = history.sort ?? ListenBackSort()
        sort.prune(now: Date())
        sort.toggleKeep(ListenBackItem.marginKey(row.interjection), at: Date())
        history.sort = sort
        saveHistory()
    }

    /// Next: on to the next Margin's chapter; the one being heard goes by (let go, unless kept). On the last one, to the
    /// end of the week.
    func next(model: Gate1AppModel) {
        guard let episode, isWeek(itemId: model.snapshot.itemId) else { return }
        let at = model.snapshot.currentMediaTimeMs ?? 0
        if let heard = episode.marginIdHeard(atMs: at) { pass([heard], save: true) }
        let target = episode.nextChapterStartMs(afterMs: at) ?? max(0, episode.durationMs - 500)
        model.hangTelemetry.labels.scoped("listenBack.next") { _ = model.seekMedia(toMediaTimeMs: target) }
    }

    /// Marks Margins as gone by (let go unless kept); saves only when something new was marked.
    private func pass(_ marginIds: [String], save: Bool) {
        guard !marginIds.isEmpty else { return }
        var sort = history.sort ?? ListenBackSort()
        guard sort.pass(marginIds, at: Date()) else { return }
        history.sort = sort
        if save { saveHistory() }
    }

    /// The week's kept Margins: the ones it plays, in play order, then any kept earlier on this walk that a remake left
    /// out (`Episode.keptMarginIds`).
    func keptRows(model: Gate1AppModel) -> [MarginRow] {
        guard let episode, let sort = history.sort, !sort.kept.isEmpty else { return [] }
        var rows: [String: MarginRow] = [:]
        for id in sort.kept.keys { rows[id] = Self.row(id, in: model) }
        return episode.keptMarginIds(sort: sort) { rows[$0]?.interjection.createdAt }.compactMap { rows[$0] }
    }

    /// The note of the week's kept Margins, written for the share sheet; nil when nothing was kept.
    func keptNoteURL(model: Gate1AppModel) async -> URL? {
        guard let episode else { return nil }
        let entries = keptRows(model: model).map { row in
            WeekKeptNote.Entry(
                marginId: ListenBackItem.marginKey(row.interjection), sourceTitle: row.itemTitle,
                placeLine: row.interjection.hasPlace ? row.placeDescription() : nil,
                words: row.fullText, createdAt: row.interjection.createdAt)
        }
        let groups = episode.similarGroups ?? []
        let outcome = await Task.detached(priority: .userInitiated) { () -> Result<URL?, Error> in
            Result {
                guard let file = WeekKeptNote.file(kept: entries, similarGroups: groups, weekStart: episode.weekStart, weekEnd: episode.weekEnd)
                else { return nil }
                return try MarginMarkdownShare.write(file, under: MarginMarkdownShare.shareDirectory)
            }
        }.value
        switch outcome {
        case .success(let url): return url
        case .failure(let error):
            model.reportFailure(error, context: "Making the note of your week failed")
            return nil
        }
    }

    // MARK: Preparing

    private static func ownMargins(_ model: Gate1AppModel) -> [Interjection] {
        model.marginRows.map(\.interjection).filter { $0.status == "active" && !ListenBackItem.isListenBack(itemId: $0.itemId) }
    }

    /// History writes go one after another, so an older copy never lands after a newer one.
    private static let historyWrites = DispatchQueue(label: "ListenBackWeek.history", qos: .utility)

    private nonisolated static func folder() -> URL? {
        (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            .map { ListenBackItem.folder(applicationSupport: $0) }
    }

    private func saveHistory() {
        guard let folder = Self.folder() else { return }
        let history = self.history
        Self.historyWrites.async { try? history.save(to: folder) }
    }

    private func loadHistoryIfNeeded() {
        guard !historyLoaded, let folder = Self.folder() else { return }
        Task { [weak self] in
            let loaded = await Task.detached(priority: .utility) { ListenBackHistory.load(from: folder) }.value
            guard let self, !self.historyLoaded else { return }
            self.history = loaded
            self.historyLoaded = true
        }
    }

    /// Everything the planner and renderer need, read from what the model already publishes.
    private struct Inputs: Sendable {
        var candidates: [ListenBackCandidate]
        var leadIns: [String: ListenBackFile]
        var ownVoices: [String: URL]
        var friendVoices: [String: URL]
        var words: [String: String]
    }

    private struct ListenBackFile: Sendable {
        let url: URL
        let marginMs: Int
    }

    /// `lookUpFiles` false: only what the Margins say, for the card's offer on the main thread (no file is read, hashed or
    /// checked); a recording counts as recorded, a timed Margin on an item as having its lead-in clip.
    private func inputs(model: Gate1AppModel, lookUpFiles: Bool = true) -> Inputs {
        let library = Dictionary(model.libraryItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let window = ListenBackPlanner.window(now: Date())
        var result = Inputs(candidates: [], leadIns: [:], ownVoices: [:], friendVoices: [:], words: [:])
        let shared = model.sharedMarginRows
        for row in model.marginRows {
            let margin = row.interjection
            guard margin.status == "active", !ListenBackItem.isListenBack(itemId: margin.itemId),
                  // A mark answered this week counts from the answer, or it would never come up (#6854).
                  margin.countedAt >= window.start else { continue }
            let id = ListenBackItem.marginKey(margin)
            let words = (margin.displayText ?? margin.cleanedTranscript ?? margin.transcript)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            result.words[id] = words
            let voice: ListenBackCandidate.Voice
            if margin.captureKind == .written || margin.audioPath == nil {
                voice = .written(words: words)
            } else {
                // The card's offer touches no file: the recording is found, and its leveled copy hashed, when ▶ makes it.
                if lookUpFiles {
                    if let path = margin.audioPath, let url = model.resolvedInterjectionAudioURL(for: path) {
                        // The leveled copy when it is ready; the week starts no leveling of its own.
                        result.ownVoices[id] = Gate1AppModel.leveledMargins.readyCopy(for: url) ?? url
                    }
                }
                // Measured off the main thread; until then its words' length stands in, for the card's first count
                // (a Margin stores no length of its own).
                let estimate = words.split(separator: " ").count * ListenBackPlanner.msPerWord
                voice = .recorded(durationMs: estimate, words: words.isEmpty ? nil : words)
            }
            let leadIn: ListenBackCandidate.LeadIn
            if let parent = Self.parent(of: margin, in: shared) {
                let name = parent.layer.displayLabel ?? "A friend"
                let parentWords = parent.interjection.approvedTranscript
                let parentKey = Self.friendKey(parent)
                result.words[parentKey] = parentWords
                if !lookUpFiles, SharedMarginAudio.isRecording(parent.interjection) {
                    leadIn = .friendMargin(senderName: name, marginId: parentKey,
                                           voice: .recorded(durationMs: parent.interjection.audioDurationMs ?? 0, words: parentWords))
                } else if lookUpFiles, let url = WrittenMarginReadings.audio(for: parent.interjection, in: parent.layer,
                                                         voiceFile: model.resolvedApplicationSupportAssetURL(for:)).voiceURL {
                    result.friendVoices[parentKey] = url
                    leadIn = .friendMargin(senderName: name, marginId: parentKey,
                                           voice: .recorded(durationMs: parent.interjection.audioDurationMs ?? 0, words: parentWords))
                } else {
                    leadIn = .friendMargin(senderName: name, marginId: parentKey, voice: .written(words: parentWords))
                }
            } else if !lookUpFiles, margin.targetType == .item, margin.anchor.mediaTimeMs != nil {
                leadIn = .sourceAudio
            } else if margin.targetType == .item, let ms = margin.anchor.mediaTimeMs, let file = model.localEpisodeFile(for: margin.itemId) {
                result.leadIns[id] = ListenBackFile(url: file, marginMs: ms)
                leadIn = .sourceAudio
            } else if let sentence = Self.lastSentence(margin.anchor.anchorBefore) {
                leadIn = .read(sentence)
            } else {
                leadIn = .none
            }
            var replies: [ListenBackCandidate.Reply] = []
            for reply in Self.replies(to: margin, in: shared) {
                let name = reply.layer.displayLabel ?? "A friend"
                let replyKey = Self.friendKey(reply)
                result.words[replyKey] = reply.interjection.approvedTranscript
                if !lookUpFiles, SharedMarginAudio.isRecording(reply.interjection) {
                    replies.append(.init(marginId: replyKey, senderName: name,
                                         voice: .recorded(durationMs: reply.interjection.audioDurationMs ?? 0, words: reply.interjection.approvedTranscript)))
                } else if lookUpFiles, let url = WrittenMarginReadings.audio(for: reply.interjection, in: reply.layer,
                                                         voiceFile: model.resolvedApplicationSupportAssetURL(for:)).voiceURL {
                    result.friendVoices[replyKey] = url
                    replies.append(.init(marginId: replyKey, senderName: name,
                                         voice: .recorded(durationMs: reply.interjection.audioDurationMs ?? 0, words: reply.interjection.approvedTranscript)))
                } else {
                    replies.append(.init(marginId: replyKey, senderName: name, voice: .written(words: reply.interjection.approvedTranscript)))
                }
            }
            let inLibrary = library[margin.itemId] != nil
            let outsideBook = OutsideBookShelf.shared.index?.entry(itemId: margin.itemId) != nil
            result.candidates.append(ListenBackCandidate(
                marginId: id, itemId: margin.itemId, sourceTitle: row.itemTitle,
                sourceLine: library[margin.itemId]?.sourceTitle,
                placeLine: margin.hasPlace ? row.placeDescription() : nil,
                chapterTitle: row.place?.chapterName,
                position: margin.hasPlace ? (margin.anchor.mediaTimeMs ?? margin.anchor.startChar) : nil,
                mediaTimeMs: margin.anchor.mediaTimeMs,
                createdAt: margin.countedAt, voice: voice, isStarred: margin.isStarredForSharing == true,
                leadIn: leadIn, replies: replies,
                cannotKeepListening: !inLibrary || outsideBook || margin.targetType != .item))
        }
        return result
    }

    /// The friend an own Margin answers, by the name the week reads ("Your reply to Sam"); nil when it answers no one here.
    static func replyName(to margin: Interjection, model: Gate1AppModel) -> String? {
        parent(of: margin, in: model.sharedMarginRows).map { $0.layer.displayLabel ?? "A friend" }
    }

    /// The friend's Margin an own Margin answers, when it is in this Library.
    private static func parent(of margin: Interjection, in shared: [SharedMarginRow]) -> SharedMarginRow? {
        guard margin.answersStop == nil, let link = margin.replyTo else { return nil } // an answer to a question is no friend's reply (#6345)
        return shared.first {
            $0.interjection.packageScopedId == link.parentPackageScopedId && $0.layer.packageDigest == link.parentPackageDigest
                && $0.layer.itemId == margin.itemId
        }
    }

    /// Friends' replies to an own Margin: shared Margins whose reply link names a packet this Margin was sent in.
    static func replies(to margin: Interjection, in shared: [SharedMarginRow]) -> [SharedMarginRow] {
        guard let sent = margin.sharedAs, !sent.isEmpty else { return [] }
        let identities = Set(sent)
        return shared.filter { row in
            row.layer.itemId == margin.itemId && (row.interjection.replyLinks ?? []).contains { identities.contains($0.parent) }
        }.sorted { $0.interjection.createdAt < $1.interjection.createdAt }
    }

    /// The last sentence of the text before a Margin, for a lead-in read aloud.
    static func lastSentence(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var sentences: [String] = []
        trimmed.enumerateSubstrings(in: trimmed.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty { sentences.append(sentence) }
        }
        return sentences.last ?? trimmed
    }

    private func prepare(model: Gate1AppModel, requested: Bool) {
        guard let support = try? model.applicationSupportDirectory(), let store = model.store else {
            card = .failed(reason: "Stopped partway")
            return
        }
        prepareTask?.cancel()
        renderWork?.cancel()
        stopRest(model: model)
        prepareGeneration += 1
        let generation = prepareGeneration
        playWhenReady = requested
        let inputs = inputs(model: model)
        let heard = history.heardMarginIds
        let sorted = sortedMarginIds
        let previous = history
        let ownMargins = Self.ownMargins(model)
        let folder = ListenBackItem.folder(applicationSupport: support)
        let now = Date()
        // After a tap, "Getting it ready…" with Stop. Started by the tab, Ready with the counts it will have: they are
        // planned now from what the Margins say, and the card's minutes settle once the recordings are measured.
        readyWhileMaking = ListenBackPlanner.plan(candidates: inputs.candidates, now: now, heardMarginIds: heard, sortedMarginIds: sorted)
            .map(Self.readyCard)
        if requested {
            card = .preparing
        } else if let ready = readyWhileMaking {
            card = ready
        }
        // The spoken lines in the listener's chosen voice (Phonon) where it can read them, the iPhone voice otherwise (Cole,
        // 2026-12-16). Asked now, on the main actor, from what is in memory; the voice itself runs off it, line by line.
        let lineVoice = WrittenMarginReadings.listenBackLineVoice()
        let work = Task.detached(priority: requested ? .userInitiated : .utility) {
            await Self.make(inputs: inputs, heard: heard, sorted: sorted, previous: previous, ownMargins: ownMargins,
                            folder: folder, store: store, now: now, lineVoice: lineVoice)
        }
        renderWork = work
        prepareTask = Task { [weak self, weak model] in
            let outcome = await work.value
            guard let self else { return }
            // A Stop that came after the week was saved can't undo it: the store holds the new week and the old one is
            // gone, so the history follows it whatever happened, and only the play waits for an unstopped run.
            let stopped = Task.isCancelled || work.isCancelled
            if case .made(let history, let planned, _) = outcome, generation == self.prepareGeneration {
                self.adopt(history, planned: planned)
                // Stopped late: the card shows the week that was saved, once no newer run is making one.
                if stopped, self.prepareTask == nil, let model {
                    self.readyWhileMaking = nil
                    self.card = history.episode.map { self.state(for: $0, model: model) } ?? .hidden
                }
            }
            guard !stopped else { return }
            self.prepareTask = nil
            self.renderWork = nil
            self.readyWhileMaking = nil
            switch outcome {
            case .notEligible, .cancelled:
                self.card = .hidden
            case .failed(let reason):
                self.card = .failed(reason: reason)
            case .made(let history, _, let rest):
                guard let model else { return }
                self.card = history.episode.map { self.state(for: $0, model: model) } ?? .hidden
                // The opening is in: the rest is made while it plays (#6498).
                if let rest { self.startRest(rest, generation: generation, model: model) }
                if self.playWhenReady, let episode = history.episode {
                    self.playWhenReady = false
                    model.hangTelemetry.labels.scoped("listenBack.play") { self.start(episode, model: model) }
                }
            }
        }
    }

    // MARK: The rest of the week (#6498)

    /// The opening is in, and plays once ▶ asked: the rest is made off the main thread, and the player moves onto the
    /// whole week at a silence (`stepOpening`).
    private func startRest(_ job: RestJob, generation: Int, model: Gate1AppModel) {
        stopRest(model: model)
        opening = job.opening
        beginRestBackgroundTime()
        let work = Task.detached(priority: .userInitiated) { await Self.makeRest(job) }
        restWork = work
        restTask = Task { [weak self] in
            let outcome = await work.value
            guard let self, !Task.isCancelled, !work.isCancelled, generation == self.prepareGeneration else { return }
            self.restTask = nil
            self.restWork = nil
            switch outcome {
            case .cancelled:
                return
            case .failed(let reason):
                // The opening plays to its end and is held there; the card says why, and its tap makes the week again
                // from its next Margin.
                self.restFailure = reason
                self.endRestBackgroundTime()
            case .made(let item, let rendered):
                self.adoptRest(item: item, rendered: rendered, plan: job.plan)
            }
        }
        watchOpening(model: model)
    }

    /// The whole week is saved: the history follows it at once (a quit now finds the whole week), and the player moves
    /// onto it at the next silence.
    private func adoptRest(item: Item, rendered: ListenBackRenderer.Rendered, plan: ListenBackPlan) {
        madeRest = item
        guard var episode = history.episode, episode.itemId == item.id else { return }
        let place = Self.places(plan: plan, rendered: rendered)
        episode.durationMs = rendered.durationMs
        episode.chapterStartsMs = place.chapters
        episode.voiceStartsMs = place.voices
        episode.madeThroughMs = nil
        history.episode = episode
        missingFileItemId = nil
        fileLookItemId = nil
        saveHistory()
    }

    /// Drops the rest being made and the watch on the opening: a new make, or Stop while held. A rest already made is
    /// not dropped from under a player still on the opening's file: the player moves onto it first (paused where it
    /// is), or that file would play to its end with nothing to take it on (audit on db41e25).
    private func stopRest(model: Gate1AppModel?) {
        if madeRest != nil, opening != nil, let model, isLoadedInPlayer(model) {
            finishOpening(model: model, movePlayer: true, resume: false)
        }
        restTask?.cancel()
        restWork?.cancel()
        openingWatch?.cancel()
        restTask = nil
        restWork = nil
        openingWatch = nil
        opening = nil
        madeRest = nil
        heldForRest = false
        restFailure = nil
        endRestBackgroundTime()
    }

    /// iOS suspends the app soon after its audio stops, so on a locked phone a held week's render and its watch would
    /// stop until the listener opened the app (audit on db41e25). This asks for the time to finish (iOS gives about 30 s
    /// once nothing plays; while the opening plays, the audio keeps the app running anyway), and gives it back once the
    /// player is on the whole week, or the rest failed or was dropped, or when iOS says the time is up.
    private func beginRestBackgroundTime() {
        guard restBackgroundTask == .invalid else { return }
        restBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "listenBack.rest") { [weak self] in
            MainActor.assumeIsolated { self?.endRestBackgroundTime() }
        }
    }

    private func endRestBackgroundTime() {
        guard restBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(restBackgroundTask)
        restBackgroundTask = .invalid
    }

    private func watchOpening(model: Gate1AppModel) {
        openingWatch?.cancel()
        openingWatch = Task { [weak self, weak model] in
            while !Task.isCancelled {
                guard let self, let model else { return }
                let wait = model.hangTelemetry.labels.scoped("listenBack.handover") { self.stepOpening(model: model) }
                guard let wait else { return }
                try? await Task.sleep(nanoseconds: UInt64(max(wait, 20)) * 1_000_000)
            }
        }
    }

    /// One look at the player while the opening may be in it: moves it onto the whole week when that is made and the
    /// player is at a silence (or paused), lets it play on into the opening's silence while the rest isn't made, stops
    /// that silence when the rest failed, and plays it on from the opening's end if it ran out. Returns how long to wait before the next look, or nil when
    /// there is nothing left to watch.
    private func stepOpening(model: Gate1AppModel) -> Int? {
        guard let opening, let episode = history.episode else { return nil }
        guard model.snapshot.itemId == episode.itemId else {
            // Not in the player: nothing to move. Once the whole week is saved, the next start plays it.
            guard madeRest != nil else {
                if let failure = restFailure {
                    // Failed with the week out of the player: nothing is held. The card says why (`observe` no longer
                    // runs for this week, audit on 68531f0), and ▶ makes it again from its next Margin.
                    stopRest(model: model)
                    card = .failed(reason: failure)
                    return nil
                }
                return 500
            }
            finishOpeningOutOfPlayer(opening, model: model)
            return nil
        }
        if model.snapshot.status.isPlaybackActive { model.tickPlaybackProgress() } // the live place, not the last tick's
        let snapshot = model.snapshot
        if snapshot.phase == .finished {
            // Read as finished all the same (a record that doesn't name its opening): play on from its last silence once
            // the rest is in, in a new session on the whole week.
            guard madeRest != nil else { return restFailure == nil ? 300 : nil }
            finishOpening(model: model, movePlayer: false, resume: false)
            pendingSeekMs = ListenBackOpening.landingMs(playheadMs: opening.durationMs, quietRangesMs: opening.quietRangesMs)
                ?? opening.durationMs
            model.startNewSession(id: episode.itemId)
            return nil
        }
        let playing = snapshot.status.isPlaybackActive
        let at = snapshot.currentMediaTimeMs
        // The opening's file played to its end: the engine holds it there, never finished (`ListenBackItem.isOpening`),
        // and it plays on when the rest is in, as a hold does.
        if !playing, let at, at >= opening.durationMs - ListenBackOpening.aimSlackMs { heldForRest = true }
        guard madeRest != nil else {
            // The rest isn't made: the opening plays on into the silence after its ending pause, never paused (Design
            // update on #6498, 2026-12-19). Only a failed rest stops the silence, and the card says why. A play by the
            // listener after that comes back here and stops again, until ▶ on the card makes the week again.
            if restFailure != nil, playing, let at, let last = opening.quietRangesMs.last, at >= last.lowerBound {
                heldForRest = true
                model.pause()
            }
            if heldForRest {
                card = restFailure.map { .failed(reason: $0) } ?? .preparing
                // Failed: only a play by the listener is left to catch, so it looks once a second, not every 300 ms.
                return restFailure == nil ? 300 : 1_000
            }
            if case .wait(let ms) = ListenBackOpening.handover(
                playheadMs: at, isPlaying: playing, rate: snapshot.playbackRate, quietRangesMs: opening.quietRangesMs) {
                return min(ms, 1_000)
            }
            return 300
        }
        // A Margin being recorded holds the player where it is: the move waits for it (review of fb6c072).
        if model.recordingNavigationIsLocked { return 500 }
        if heldForRest || !playing {
            // Paused (held, at the file's end, or by the listener): the move is silent, so it happens now, and a held
            // week plays on.
            finishOpening(model: model, movePlayer: true, resume: heldForRest)
            return nil
        }
        switch ListenBackOpening.handover(
            playheadMs: at, isPlaying: true, rate: snapshot.playbackRate, quietRangesMs: opening.quietRangesMs) {
        case .now:
            finishOpening(model: model, movePlayer: true, resume: false)
            return nil
        case .wait(let ms):
            return min(ms, 1_000)
        case .noneLeft:
            // Past the last safe point: it plays out to the file's end, is held there, and moves at the next look.
            return 300
        }
    }

    /// The rest is made with the week out of the player. Its saved session may have been left in the opening's silence,
    /// past where the whole week goes on: that place is moved back to the ending pause's middle first, so a resume from
    /// any control starts there and not partway into the next Margin (audit on a513a72).
    private func finishOpeningOutOfPlayer(_ opening: ListenBackRenderer.Rendered, model: Gate1AppModel) {
        pullBackToResumeCap(model: model)
        finishOpening(model: model, movePlayer: false, resume: false)
    }

    /// Moves the week's saved session back to its resume cap (`ListenBackOpening.ResumeCap`) while it is out of the
    /// player, so the next resume, from any control, starts there. Nothing to do with no cap, or while the opening is
    /// still the week's file (it plays its silence on, and the handover lands at the cap).
    private func pullBackToResumeCap(model: Gate1AppModel) {
        guard let episode, let cap = episode.resumeCap, let sessionId = cap.sessionId, let engine = model.engine,
              !isLoadedInPlayer(model) else { return }
        try? engine.pullBackGeneratedMediaPlace(sessionId: sessionId, toMediaTimeMs: cap.ms)
    }

    /// The player leaves the opening: onto the whole week now, or (not in the player) at its next start. The opening's
    /// file goes once nothing plays it.
    ///
    /// The player is sent to the middle of the silence it is in (`ListenBackOpening.landingMs`), never the live place
    /// there: with the player's seek tolerance, the live place could land in a word (audit on db41e25).
    private func finishOpening(model: Gate1AppModel, movePlayer: Bool, resume: Bool) {
        guard let item = madeRest else { return }
        let landing = opening.flatMap {
            ListenBackOpening.landingMs(playheadMs: model.snapshot.currentMediaTimeMs, quietRangesMs: $0.quietRangesMs)
        }
        openingWatch?.cancel()
        openingWatch = nil
        opening = nil
        madeRest = nil
        heldForRest = false
        restFailure = nil
        endRestBackgroundTime()
        var moved = !movePlayer
        if movePlayer, let engine = model.engine {
            do {
                model.snapshot = try engine.extendGeneratedMedia(item: item, atMediaTimeMs: landing)
                moved = true
            } catch {
                moveFailed(model: model, at: landing ?? model.snapshot.currentMediaTimeMs, resume: resume)
            }
        }
        // In the player at the landing (the cap's place): the cap is done, and a later move is the listener's own.
        if moved, movePlayer, history.episode?.resumeCap != nil {
            history.episode?.resumeCap = nil
            saveHistory()
        }
        if moved, resume { model.resumePlayback() }
        if let state = history.episode.map({ state(for: $0, model: model) }) { card = state }
        // The opening's file goes only once nothing plays it; a move that failed leaves it for the next make to remove.
        guard moved, let keep = item.media?.url.flatMap(URL.init(string:))?.lastPathComponent else { return }
        Task.detached(priority: .utility) {
            guard let folder = Self.folder() else { return }
            ListenBackItem.removeEarlierRenders(in: folder, keeping: keep)
        }
    }

    /// The player couldn't be moved onto the whole week (audit on db41e25). The engine keeps the opening's record, so
    /// its file never reads as the week's end, but nothing would take it on from there: the whole week, saved, takes
    /// over from the same place, in a new session when it was to play, else on the next ▶.
    private func moveFailed(model: Gate1AppModel, at place: Int?, resume: Bool) {
        guard let episode = history.episode else { return }
        if resume || model.snapshot.status.isPlaybackActive {
            pendingSeekMs = place
            model.startNewSession(id: episode.itemId)
            return
        }
        if let place, place > 0 {
            history.episode?.pausedAtMs = place
            saveHistory()
        }
        if !model.recordingNavigationIsLocked { model.dismissMiniPlayer() }
    }

    /// A newly made week: the history (saved on the serial queue, so no older write lands after it), the Margins it
    /// plays, and its covers.
    private func adopt(_ history: ListenBackHistory, planned: [String: Interjection]) {
        self.history = history
        // A new render: its file is there, and the next refresh looks again.
        missingFileItemId = nil
        fileLookItemId = nil
        self.planned = planned
        saveHistory()
        var covers: [String] = []
        for id in history.episode?.marginIds ?? [] {
            if let item = planned[id]?.itemId, !covers.contains(item) { covers.append(item) }
        }
        coverItemIds = Array(covers.prefix(3))
    }

    private enum Outcome: Sendable {
        case notEligible
        case cancelled
        case failed(String)
        /// The week, or only its opening, made and saved; with what the rest needs when only the opening was made.
        case made(ListenBackHistory, [String: Interjection], RestJob?)
    }

    /// What making the rest of the week needs (#6498): the plan, the files, and the opening it goes on from.
    private struct RestJob: Sendable {
        var plan: ListenBackPlan
        var sources: ListenBackRenderer.Sources
        var folder: URL
        var opening: ListenBackRenderer.Rendered
        var store: SQLiteSessionStore
        var now: Date
        var lineVoice: ListenBackRenderer.LineVoice?
    }

    private enum RestOutcome: Sendable {
        case cancelled
        case failed(String)
        case made(Item, ListenBackRenderer.Rendered)
    }

    /// Off the main thread: measures the recordings, plans, renders, saves the week's item and replaces the old one.
    private nonisolated static func make(
        inputs: Inputs, heard: Set<String>, sorted: Set<String>, previous: ListenBackHistory, ownMargins: [Interjection],
        folder: URL, store: SQLiteSessionStore, now: Date, lineVoice: ListenBackRenderer.LineVoice?
    ) async -> Outcome {
        var candidates = inputs.candidates
        for index in candidates.indices {
            candidates[index].voice = await measured(candidates[index].voice, url: inputs.ownVoices[candidates[index].marginId])
            for reply in candidates[index].replies.indices {
                let id = candidates[index].replies[reply].marginId
                candidates[index].replies[reply].voice = await measured(candidates[index].replies[reply].voice, url: inputs.friendVoices[id])
            }
        }
        guard let plan = ListenBackPlanner.plan(candidates: candidates, now: now, heardMarginIds: heard, sortedMarginIds: sorted) else {
            return .notEligible
        }
        // The opening alone first (#6498): through the Margin a paused week picks up at, else the first one. It plays at
        // once, and the rest is made while it plays. A week of one Margin is made whole. A remake that left sorted Margins
        // out holds only Margins still to hear and starts at its top (#6353), so its opening is its first Margin.
        let resumeAt = plan.sortedLeftOut == 0
            ? previous.episode?.resumeIndex(inRemakeFor: plan.weekStart, marginIds: plan.marginIds) ?? 0 : 0
        let split = ListenBackOpening.splitIndex(of: plan, throughStop: resumeAt)
        let token = String(UUID().uuidString.lowercased().prefix(8))
        // An opening's file says so by its name: the player holds at its end and never reads it as the week's end
        // (`ListenBackItem.isOpening`; audit on db41e25).
        let output = folder.appendingPathComponent(
            ListenBackItem.audioFileName(weekStart: plan.weekStart, token: token, opening: split != nil))
        let sources = ListenBackRenderer.Sources(
            leadIn: { id in inputs.leadIns[id].map { (url: $0.url, marginMs: $0.marginMs) } },
            ownVoice: { inputs.ownVoices[$0] },
            friendVoice: { inputs.friendVoices[$0] },
            words: { inputs.words[$0] })
        let rendered: ListenBackRenderer.Rendered
        // Each render has a work folder of its own: a render still finishing after Stop never deletes a newer one's lines.
        let work = folder.appendingPathComponent("work", isDirectory: true).appendingPathComponent(token, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            rendered = try await ListenBackRenderer(lineVoice: lineVoice).render(
                plan: plan, sources: sources, workFolder: work, outputURL: output, throughPart: split)
        } catch ListenBackRenderer.Failure.noSpace {
            return .failed("Needs 40 MB free")
        } catch {
            return Task.isCancelled ? .cancelled : .failed("Stopped partway")
        }
        // Stopped after the render: nothing is saved, and the old week stays.
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: output)
            return .cancelled
        }
        let item = ListenBackItem.makeItem(plan: plan, audioURL: rendered.audioURL, durationMs: rendered.durationMs, createdAt: now)
        do {
            try await StoreReader(store).read(priority: .utility) { store in
                // The previous week goes for good; it holds no Margins, since thoughts go to their sources.
                if let old = previous.episode?.itemId { try store.purgeGeneratedItem(id: old) }
                try store.saveItem(item)
                try store.saveTranscriptTimeline(SourceTranscriptTimeline(
                    id: ListenBackItem.transcriptId(itemId: item.id), itemId: item.id, createdAt: now, timeline: rendered.timeline))
            }
        } catch {
            try? FileManager.default.removeItem(at: output)
            return .failed("Stopped partway")
        }
        // Earlier renders' files, now unused. By name: a URL comparison deleted the new file on a phone (#6308).
        ListenBackItem.removeEarlierRenders(in: folder, keeping: output.lastPathComponent)
        var history = previous
        let isOpening = split != nil
        let place = Self.places(plan: plan, rendered: rendered)
        history.episode = .init(
            itemId: item.id, weekStart: plan.weekStart, weekEnd: plan.weekEnd, madeAt: now, marginIds: plan.marginIds,
            fingerprints: ListenBackStaleness.fingerprints(plan: plan, ownMargins: ownMargins), weekTotal: plan.weekTotal,
            sourceCount: plan.sourceCount,
            // The opening's own length would make its end read as the week's end ("0 min left", the last Margin): the
            // planned length stands in until the rest is made.
            durationMs: isOpening ? max(plan.estimatedMs, (rendered.openingEndMs ?? rendered.durationMs) + 2_000) : rendered.durationMs,
            chapterStartsMs: place.chapters, voiceStartsMs: place.voices,
            noLeadInMarginIds: plan.stops.compactMap { stop -> String? in
                if case .none = stop.candidate.leadIn { return stop.candidate.marginId }
                return nil
            },
            similarGroups: plan.similarGroups,
            // A remake of a walk not heard to its end keeps what was kept on it; a new walk starts with none (audit on c43fab8).
            carriedKeptMarginIds: ListenBackHistory.Episode.keptCarried(replacing: previous.episode, sort: previous.sort),
            madeThroughMs: isOpening ? rendered.openingEndMs ?? rendered.durationMs : nil)
        // A paused week is remade from its next Margin on (Design), by the same decision the card shows
        // (`Episode.resumeIndex`).
        // Not when sorted Margins were left out: the remake holds only Margins still to hear, so it starts at its top.
        if plan.sortedLeftOut == 0, let index = previous.episode?.resumeIndex(inRemakeFor: plan.weekStart, marginIds: plan.marginIds),
           let starts = history.episode?.chapterStartsMs, index < starts.count, starts[index] > 0, starts[index] < Int.max {
            history.episode?.pausedAtMs = starts[index]
        }
        // Saved by `adopt` on the main actor's serial history queue, not here, so a later pause's write can't be overtaken.
        let byKey = Dictionary(ownMargins.map { (ListenBackItem.marginKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        let rest = isOpening
            ? RestJob(plan: plan, sources: sources, folder: folder, opening: rendered, store: store, now: now, lineVoice: lineVoice)
            : nil
        return .made(history, byKey.filter { plan.marginIds.contains($0.key) }, rest)
    }

    /// Where each Margin's chapter and own voice start in `rendered`, in `plan.marginIds` order. A Margin not made yet
    /// (the opening's rest, #6498) starts at `Int.max`: never "Margin 5 of 9" before it is there, and no thought placed
    /// in it.
    private nonisolated static func places(plan: ListenBackPlan, rendered: ListenBackRenderer.Rendered) -> (chapters: [Int], voices: [Int]) {
        let starts = Dictionary(rendered.timeline.chapters.map { ($0.id, $0.startMs) }, uniquingKeysWith: { first, _ in first })
        let chapters = plan.marginIds.map { starts[ListenBackItem.chapterId(marginId: $0)] ?? Int.max }
        let voices = zip(plan.marginIds, chapters).map { id, chapter in rendered.marginStartsMs[id] ?? chapter }
        return (chapters, voices)
    }

    /// Off the main thread: renders the rest of the week after its opening (the opening's file goes in first, so the
    /// times match) and saves the week's item and timeline over the opening's. The opening's file stays until the
    /// player has moved off it.
    private nonisolated static func makeRest(_ job: RestJob) async -> RestOutcome {
        let token = String(UUID().uuidString.lowercased().prefix(8))
        let output = job.folder.appendingPathComponent(ListenBackItem.audioFileName(weekStart: job.plan.weekStart, token: token))
        let rendered: ListenBackRenderer.Rendered
        let work = job.folder.appendingPathComponent("work", isDirectory: true).appendingPathComponent(token, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: work) }
        do {
            rendered = try await ListenBackRenderer(lineVoice: job.lineVoice).render(
                plan: job.plan, sources: job.sources, workFolder: work, outputURL: output, continuing: job.opening)
        } catch ListenBackRenderer.Failure.noSpace {
            return .failed("Needs 40 MB free")
        } catch {
            return Task.isCancelled ? .cancelled : .failed("Stopped partway")
        }
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: output)
            return .cancelled
        }
        let item = ListenBackItem.makeItem(plan: job.plan, audioURL: rendered.audioURL, durationMs: rendered.durationMs, createdAt: job.now)
        do {
            try await StoreReader(job.store).read(priority: .utility) { store in
                try store.saveItem(item)
                try store.saveTranscriptTimeline(SourceTranscriptTimeline(
                    id: ListenBackItem.transcriptId(itemId: item.id), itemId: item.id, createdAt: job.now, timeline: rendered.timeline))
            }
        } catch {
            try? FileManager.default.removeItem(at: output)
            return .failed("Stopped partway")
        }
        return .made(item, rendered)
    }

    /// A recording's length from its file; with no file, its words read aloud stand in.
    private nonisolated static func measured(_ voice: ListenBackCandidate.Voice, url: URL?) async -> ListenBackCandidate.Voice {
        guard case .recorded(let known, let words) = voice else { return voice }
        if let url, let duration = try? await AVURLAsset(url: url).load(.duration), duration.seconds.isFinite, duration.seconds > 0 {
            return .recorded(durationMs: Int(duration.seconds * 1_000), words: words)
        }
        if known > 0, url != nil { return voice }
        guard let words, !words.isEmpty else { return .recorded(durationMs: 0, words: nil) }
        return .recorded(durationMs: words.split(separator: " ").count * ListenBackPlanner.msPerWord, words: words)
    }
}

private extension SharedMarginAudio {
    /// The file a friend's Margin plays from, when it has one ready.
    var voiceURL: URL? {
        switch self {
        case .voiceFile(let url): url
        case .readingReady(_, let url): url
        default: nil
        }
    }
}
