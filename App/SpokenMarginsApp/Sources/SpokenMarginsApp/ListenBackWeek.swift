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
        guard ListenBackPlanner.isEligible(createdAt: own.map(\.createdAt), now: Date()) || episodeIsUnderWay(model) else {
            if prepareTask == nil { card = .hidden }
            return
        }
        if prepareTask != nil { return } // being made: Ready, or "Getting it ready…" after a tap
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
            prepare(model: model, requested: true)
        case .ready:
            if prepareTask != nil {
                // Ready on the card while it is made in the background: now it was asked for.
                playWhenReady = true
                card = .preparing
                return
            }
            guard let episode, verdict(for: episode, model: model) == .fresh, hasRenderedFile(episode) else {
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
        guard let episode, isWeek(itemId: snapshot.itemId) else {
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
        if resumed, let model, prepareTask == nil, !model.recordingNavigationIsLocked,
           verdict(for: episode, model: model) == .remakeBeforePlaying {
            // Resumed from a control that never reaches `play` (the mini-player, Now Playing, the Lock Screen) after a
            // Margin was deleted or edited, or a sender hidden: the old file must not play on (audit on 453135c).
            model.hangTelemetry.labels.scoped("listenBack.remakeOnResume") {
                model.dismissMiniPlayer()
                prepare(model: model, requested: true)
            }
            return
        }
        var changed = episode
        // Every Margin that has gone by is sorted (#6353): kept if Keep was tapped, let go otherwise.
        let ended = snapshot.phase == .finished
        let playheadMs = snapshot.currentMediaTimeMs ?? 0
        let now = Date()
        let last = lastHeard?.madeAt == episode.madeAt ? lastHeard : nil
        lastHeard = (episode.madeAt, playheadMs, now, active, snapshot.playbackRate)
        let playable = ListenBackSort.playableMs(elapsed: last.map { now.timeIntervalSince($0.at) } ?? 0, wasPlaying: last?.playing ?? false,
                                                 rate: max(last?.rate ?? 1, snapshot.playbackRate))
        pass(episode.passedMarginIds(fromMs: last?.ms, toMs: playheadMs, ended: ended, playableMs: playable), save: !ended)
        if ended {
            if episode.heardAt == nil {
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
                  margin.createdAt >= window.start else { continue }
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
                createdAt: margin.createdAt, voice: voice, isStarred: margin.isStarredForSharing == true,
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
            if case .made(let history, let planned) = outcome, generation == self.prepareGeneration {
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
            case .made(let history, _):
                guard let model else { return }
                self.card = history.episode.map { self.state(for: $0, model: model) } ?? .hidden
                if self.playWhenReady, let episode = history.episode {
                    self.playWhenReady = false
                    model.hangTelemetry.labels.scoped("listenBack.play") { self.start(episode, model: model) }
                }
            }
        }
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
        case made(ListenBackHistory, [String: Interjection])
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
        let token = String(UUID().uuidString.lowercased().prefix(8))
        let output = folder.appendingPathComponent(ListenBackItem.audioFileName(weekStart: plan.weekStart, token: token))
        let sources = ListenBackRenderer.Sources(
            leadIn: { id in inputs.leadIns[id].map { (url: $0.url, marginMs: $0.marginMs) } },
            ownVoice: { inputs.ownVoices[$0] },
            friendVoice: { inputs.friendVoices[$0] },
            words: { inputs.words[$0] })
        let rendered: ListenBackRenderer.Rendered
        do {
            rendered = try await ListenBackRenderer(lineVoice: lineVoice).render(plan: plan, sources: sources, workFolder: folder.appendingPathComponent("work"),
                                                             outputURL: output)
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
        let starts = Dictionary(rendered.timeline.chapters.map { ($0.id, $0.startMs) }, uniquingKeysWith: { first, _ in first })
        history.episode = .init(
            itemId: item.id, weekStart: plan.weekStart, weekEnd: plan.weekEnd, madeAt: now, marginIds: plan.marginIds,
            fingerprints: ListenBackStaleness.fingerprints(plan: plan, ownMargins: ownMargins), weekTotal: plan.weekTotal,
            sourceCount: plan.sourceCount, durationMs: rendered.durationMs,
            chapterStartsMs: plan.marginIds.map { starts[ListenBackItem.chapterId(marginId: $0)] ?? 0 },
            voiceStartsMs: plan.marginIds.map { rendered.marginStartsMs[$0] ?? starts[ListenBackItem.chapterId(marginId: $0)] ?? 0 },
            noLeadInMarginIds: plan.stops.compactMap { stop -> String? in
                if case .none = stop.candidate.leadIn { return stop.candidate.marginId }
                return nil
            },
            similarGroups: plan.similarGroups,
            // A remake of a walk not heard to its end keeps what was kept on it; a new walk starts with none (audit on c43fab8).
            carriedKeptMarginIds: ListenBackHistory.Episode.keptCarried(replacing: previous.episode, sort: previous.sort))
        // A paused week is remade from its next Margin on (Design), by the same decision the card shows
        // (`Episode.resumeIndex`).
        // Not when sorted Margins were left out: the remake holds only Margins still to hear, so it starts at its top.
        if plan.sortedLeftOut == 0, let index = previous.episode?.resumeIndex(inRemakeFor: plan.weekStart, marginIds: plan.marginIds),
           let starts = history.episode?.chapterStartsMs, index < starts.count, starts[index] > 0 {
            history.episode?.pausedAtMs = starts[index]
        }
        // Saved by `adopt` on the main actor's serial history queue, not here, so a later pause's write can't be overtaken.
        let byKey = Dictionary(ownMargins.map { (ListenBackItem.marginKey($0), $0) }, uniquingKeysWith: { first, _ in first })
        return .made(history, byKey.filter { plan.marginIds.contains($0.key) })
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
