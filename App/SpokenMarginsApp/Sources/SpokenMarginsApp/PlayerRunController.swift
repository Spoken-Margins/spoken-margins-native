import Foundation
import SessionKit
import SessionKitPersistence
#if canImport(UIKit)
import UIKit
#endif

/// Our own player's recent playing, kept so a Margin from the Watch or the Lock Screen, taken with no live session while
/// Spoken Margins was playing an item, lands on that item at the time it was taken (#2542; `docs/design/live-sessions/
/// DESIGN.md` section 2 point 12). The model reports each snapshot here (`note`), `PlayerRunRecorder` turns them into
/// runs of steady playback, and `WatchMarginReceiver` hands the runs to `LiveSessionFiling` and each placement back to
/// `fileOntoPlayerItem`. A Lock Screen Mark becomes a written Margin there (#3203), and a Watch Margin taken while an
/// article played its publisher's recording lands on the article's words. A placement that can't be written (an item with
/// no session, a failed write) returns false, and the receiver files it as a quick session as before, so a Margin is never lost.
///
/// All of it runs on the main actor, deliberately: the write moves the item's saved place for a few milliseconds and puts it
/// back (`PlayerItemMargin`), and the engine names a spoken Margin from the count of the session's Margins. The model's own
/// Margin saves and the player's saves run on the main actor, so running here keeps this write from interleaving with them
/// (an off-main write could take the same Margin id as an in-app Save, or put back a stale place). It is a handful of rows.
@MainActor
enum PlayerRunController {
    private static var recorder = PlayerRunRecorder()
    private static weak var model: Gate1AppModel?
    /// The Library's store, once the model has reported to this controller; nil before that.
    static var store: SQLiteSessionStore? { model?.store }
    /// What the Watch was last told the player has loaded (#3494).
    private static var publishedNowPlaying: WatchNowPlaying?

    /// Whether the app runs in the background with no screen, as when a Watch transfer woke it (#6522). Replaceable in tests.
    static var appIsInBackground: () -> Bool = {
        #if canImport(UIKit)
        UIApplication.shared.applicationState == .background
        #else
        false
        #endif
    }
    /// How long a placement waits for the screen's own Library open in the foreground before it files as a quick session
    /// (#6522). A ceiling, not a delay: it returns as soon as the Library is open. Replaceable in tests.
    static var foregroundLibraryWait: Duration = .seconds(15)

    /// Called once at launch with the app's model, before any Watch transfer that woke the app is filed (#6522). Until now
    /// the model reached this controller only with its first snapshot change, which a launch with nothing playing (such as a
    /// background launch by the Watch's own file transfer) never makes, so an "On this episode" Margin went to a quick session.
    static func attach(_ model: Gate1AppModel) {
        self.model = model
    }

    /// Makes the Library ready before a Margin is written onto an item (#6522). The store opens when the root view first
    /// appears (`Gate1RootView`), which a background launch never does, and `fileOntoPlayerItem` with no store filed the
    /// Margin as a quick session. Here:
    /// - a launch's Library read already running is waited for, never taken over (that read is off the main thread, #3752);
    /// - in the background, with no screen to open it, the Library is opened here, as the Follow Podcasts Shortcut does;
    /// - in the foreground the screen's own open is waited for, up to `foregroundLibraryWait`, so the main thread is not
    ///   held by a Library read while the first screen draws (#3752). Past that the placement files as a quick session.
    /// Returns true when the store is open.
    @discardableResult
    static func prepareForPlacement() async -> Bool {
        guard let model else { return false }
        await model.launchLibraryRead.settled()
        if model.store != nil { return true }
        if appIsInBackground() {
            MainThreadOperationLabels.shared.scoped("watch.placement.bootstrap") { model.bootstrapLibraryIfNeeded() }
            return model.store != nil
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: foregroundLibraryWait)
        while clock.now < deadline {
            // A poll on the main actor, only while an item-aimed Margin waits on a launch whose screen has not opened the
            // Library yet; nothing else waits on it except the next filing pass.
            try? await Task.sleep(for: .milliseconds(100))
            guard let model = self.model else { return false }
            await model.launchLibraryRead.settled()
            if model.store != nil, !model.launchLibraryRead.isReading { return true }
            if model.libraryAccessError != nil { return false } // the open failed: no point waiting out the ceiling
        }
        return self.model?.store != nil
    }

    /// Notes what the player reports now. Cheap: a few comparisons.
    static func note(_ snapshot: SessionSnapshot, in model: Gate1AppModel, at time: Date = Date()) {
        self.model = model
        // The file the engine plays, so a place is kept with the clock it is on (#4779).
        recorder.observe(PlayerRunRecorder.observation(of: snapshot, mediaURL: model.openSessionMediaURL), at: time)
        // The Watch moves the position on by itself, so only a change it could not predict is sent (#3494).
        // A spoken note's file goes with the board, so a Watch Margin carries the clock its place is on (#4779). Only a
        // note has two clocks; other items send none and keep the board small.
        ListenBackWeek.shared.observe(snapshot: snapshot) // the week's paused place and its end (#5630)
        let item = model.engine?.currentItem
        let noteFile = item.flatMap { ListenBackItem.isNativeGeneratedAudio(mediaType: $0.mediaType) ? $0.media?.url : nil }
        let next = WatchNowPlayingFeed.nowPlaying(from: snapshot, at: time, mediaFile: noteFile)
        if WatchNowPlayingFeed.shouldPublish(previous: publishedNowPlaying, next: next) {
            publishedNowPlaying = next
            WatchMarginReceiver.shared.nowPlayingChanged(next)
        }
    }

    /// The paused item's Live Activity ended (#6708): the Watch drops the item too, so its Home and the complication's tap
    /// no longer offer "On this episode" for an item the listener left. `publishedNowPlaying` stays as it was, so the
    /// same paused item is not sent again; the next change (Play, a seek, another item) sends the board as usual.
    static func pausedCardEnded() {
        guard let published = publishedNowPlaying, !published.isPlaying else { return }
        WatchMarginReceiver.shared.nowPlayingChanged(nil)
        model?.recordDeveloperDiagnostic("watch.paused_item_dropped", ["itemId": published.itemId])
    }

    /// Which file each item had attached, and since when, newest last (#4779).
    static func filesAttached() -> [LiveSessionFiling.FileAttachment] {
        recorder.filesAttached
    }

    /// Runs a Watch transport command on the player, through the same compact command path as the Lock Screen (#3494).
    /// Nothing runs with no item loaded, or while a Margin records on the phone, which a skip or a play would end.
    static func runWatchTransport(_ transport: WatchTransport) {
        guard let model, WatchNowPlayingFeed.nowPlaying(from: model.snapshot, at: Date()) != nil, !model.snapshot.isRecording else {
            self.model?.recordDeveloperDiagnostic("transport.watch_ignored", ["command": transport.rawValue])
            return
        }
        // A mark changes nothing that plays, so it also leaves any resume hold as it is (#6854).
        guard let command = transport.compactCommand else {
            model.markThisPlace(showsStrip: false)
            return
        }
        let before = WatchMarginResumeHold.Player(snapshot: model.snapshot)
        model.dispatchGate2CompactCommand(command, origin: "watch")
        // A Watch pause that stopped a playing item is held, so Done on the Watch's Margin can play it again (#6695).
        // Any other Watch command ends the hold; the listener's other moves are caught by the hold's own checks.
        watchMarginHold = transport == .pause
            ? WatchMarginResumeHold.afterWatchPause(before: before, after: .init(snapshot: model.snapshot), at: Date())
            : nil
    }

    /// The pause the Watch made for a Margin, kept until Done plays it again (#6695).
    private(set) static var watchMarginHold: WatchMarginResumeHold?

    /// A Watch Margin's details (fast lane) or file (sure lane) arrived: play the item it paused again when the listener
    /// tapped Done and nothing moved since (#6695). The first copy to arrive resumes; a later one finds no hold. A resume
    /// the player refused (still paused afterwards) stays held for the other copy. Each decision goes to Diagnostics with
    /// its lane and whether the app was in the background, so a failure names its hop.
    static func resumeAfterWatchMargin(_ margin: WatchMarginTransfer, lane: String, now: Date = Date()) {
        guard margin.resumesItemId != nil else { return }
        let player = model.map { WatchMarginResumeHold.Player(snapshot: $0.snapshot) }
            ?? .init(itemId: nil, isPlaying: false, isPaused: false, positionMs: nil)
        let outcome = WatchMarginResumeHold.decide(hold: watchMarginHold, margin: margin, player: player, now: now)
        var details = [
            "outcome": outcome.rawValue, "lane": lane, "appState": appIsInBackground() ? "background" : "foreground",
            "arrivedAfterMs": String(Int(now.timeIntervalSince(margin.phoneEnd) * 1_000)),
        ]
        guard outcome == .resume, let model, var hold = watchMarginHold else {
            model?.recordDeveloperDiagnostic("watch.margin_resume", details)
            // An answer about this hold's Margin spends it, so the other lane's copy can never start playback the listener
            // has since started and stopped by hand. A late copy of an earlier Margin leaves it for the current one.
            if outcome.spendsHold { watchMarginHold = nil }
            return
        }
        hold.attempts += 1
        watchMarginHold = hold
        model.dispatchGate2CompactCommand(.play, origin: "watch")
        let resumed = model.snapshot.status.isPlaybackActive
        details["resumed"] = String(resumed)
        model.recordDeveloperDiagnostic("watch.margin_resume", details)
        if resumed { watchMarginHold = nil }
    }

    static func observation(of snapshot: SessionSnapshot) -> PlayerRunRecorder.Observation {
        PlayerRunRecorder.observation(of: snapshot)
    }

    /// The runs to file against, newest last.
    static func runs(at now: Date = Date()) -> [LiveSessionFiling.PlayerRun] {
        recorder.runs(at: now)
    }

    /// Writes a placement onto its item. True when it is there; false leaves nothing written, and `onFailure` gets why.
    static func fileOntoPlayerItem(_ placement: LiveSessionFileWorker.PlayerPlacement, onFailure: (any Error) -> Void) -> Bool {
        guard let model, let store = model.store else { return false }
        // Taken while the week's Listen Back played: a thought on the source of the Margin being heard (#5630).
        let redirect: (Interjection) -> Interjection? = { [weak model] draft in
            MainActor.assumeIsolated {
                guard let model else { return nil }
                return ListenBackWeek.shared.placedThought(for: draft, model: model)
            }
        }
        let saved: Interjection
        do {
            if let audioPath = placement.audioPath {
                saved = try PlayerItemMargin.placeSpoken(
                    audioPath: audioPath, atMediaTimeMs: placement.positionMs, markedAt: placement.markedAt,
                    itemId: placement.itemId, repository: store, readAloudPlace: readAloudPlace(for: placement),
                    playedOnMediaURL: placement.playingThen?.playingMediaURL, // the file it was taken on (#4779)
                    playedFromRun: placement.playingThen?.source == .playerRun,
                    redirect: redirect
                )
            } else {
                // A Lock Screen Mark: a written Margin with words that say what it is (#3203).
                saved = try PlayerItemMargin.placeMark(
                    atMediaTimeMs: placement.positionMs, markedAt: placement.markedAt, itemId: placement.itemId, repository: store,
                    playedOnMediaURL: placement.playingThen?.playingMediaURL,
                    playedFromRun: placement.playingThen?.source == .playerRun,
                    redirect: redirect
                )
            }
        } catch {
            model.diagnostics["playerItemMargin"] = "filed as quick: \(SafeErrorText.describe(error))"
            onFailure(error)
            return false
        }
        model.diagnostics["playerItemMargin"] = "placed \(saved.id)"
        model.hangTelemetry.labels.scoped("playerItemMargin") {
            model.scheduleTranscription(for: saved)
            model.refreshMarginRowsInBackground(forItem: placement.itemId)
            if model.activeItemId == placement.itemId { model.refreshSelectedItemInBackground() }
        }
        return true
    }

    /// For an article read aloud with the on-device voice, which has no media time: the text place it was paused at when
    /// the Watch began recording. A Margin the listener aimed at the item ("On this episode") with no pause on record
    /// goes to the article's saved place rather than a quick session; one nobody aimed there gets no text place (#4561).
    private static func readAloudPlace(for placement: LiveSessionFileWorker.PlayerPlacement) -> PlayerItemMargin.ReadAloudPlace? {
        if let char = recorder.readAloudPlace(itemId: placement.itemId, near: placement.markedAt) { return .textOffset(char) }
        return placement.aimedAtItem ? .savedPlace : nil
    }

    /// The listener deleted a Margin on the Watch that the phone may already have put on an item: marks it deleted there
    /// too (#2542 audit). The scan runs off the main thread; it only sets one Margin's status, which cannot take an id
    /// another save is choosing.
    static func withdrawWatchMargin(id: String) async {
        guard let model, let store = model.store else { return }
        let audioPath = WatchMarginTransfer(id: id, wallStart: Date(timeIntervalSince1970: 1), durationMs: 0).audioPath
        let touched = await Task.detached(priority: .utility) { () -> [String] in
            guard let sessions = try? store.loadSessions() else { return [] }
            return PlayerItemMargin.withdraw(audioPath: audioPath, in: sessions, repository: store) { margin in
                try store.updateInterjection(id: margin.id, sessionId: margin.sessionId) { $0.status = "deleted" } != nil
            }
        }.value
        guard !touched.isEmpty else { return }
        model.diagnostics["playerItemMargin"] = "withdrawn from \(touched.count) source(s)"
        for itemId in touched {
            model.refreshMarginRowsInBackground(forItem: itemId)
            if model.activeItemId == itemId { model.refreshSelectedItemInBackground() }
        }
    }
}
