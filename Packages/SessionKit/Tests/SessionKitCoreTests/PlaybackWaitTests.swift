import XCTest
@testable import SessionKit
@testable import SessionKitPersistence

/// #7196: audio that goes silent, or fails, after its start was confirmed is told in words, and stops.
final class PlaybackWaitTests: XCTestCase {
    private final class Player: AudioPlaybackClient {
        var log: [String] = []
        var ms = 60_000
        var start: PlaybackStartStatus = .confirmed
        var transport: PlaybackTransportState? = .playing
        func prepareSpeechText(_ t: String) throws -> String { t }
        func play(targetId: String) throws { log.append("play") }
        func play(targetId: String, from: Int) throws { log.append("play") }
        func play(targetId: String, fromMediaTimeMs: Int) throws { log.append("play") }
        func pause() throws { log.append("pause"); transport = .paused }
        func stop() throws { log.append("stop") }
        func currentCharOffset() -> Int? { nil }
        /// The clock moves while the player is playing, as a real one does.
        func currentMediaTimeMs() -> Int? {
            if transport == .playing, !frozen { ms += 250 }
            return ms
        }
        var frozen = false
        func currentPlaybackPosition() -> PlaybackPosition? {
            PlaybackPosition(mediaTimeMs: ms, durationMs: 4_740_000, anchorConfidence: .mediaTime)
        }
        func playbackStartStatus(targetId: String) -> PlaybackStartStatus { start }
        func playbackTransportState(targetId: String) -> PlaybackTransportState? { transport }
    }

    private var clock = Date(timeIntervalSince1970: 1_000_000)

    private func episode(url: String = "https://cdn.example.com/e.mp3") -> Item {
        Item(id: "e", title: "E", mediaType: TargetType.transcriptBackedMedia.rawValue, text: nil,
             externalReference: "https://example.com/e", status: "ready", externalReferenceType: "url",
             media: ItemMedia(sourceType: .remoteStream, url: url, durationMs: 4_740_000))
    }

    private func engine(_ item: Item, _ player: Player) -> SessionEngine {
        SessionEngine(
            profile: RuntimeCapabilityProfile(id: "p", displayName: "p", capabilities: [
                "sync": ["canonical_persistence"], "playback": ["realtime_tts", "native_media"],
                "interjection": ["record_audio", "capture_media_anchor"], "timeline": ["chapter_timing"]
            ]),
            repository: InMemorySessionRepository(items: [item.id: item]), audio: player,
            playbackStartTimeout: 10, now: { [unowned self] in self.clock }
        )
    }

    private func playing(url: String = "https://cdn.example.com/e.mp3") throws -> (SessionEngine, Player) {
        let player = Player()
        let engine = engine(episode(url: url), player)
        _ = try engine.startSession(itemId: "e")
        _ = try engine.syncPlaybackProgress()
        XCTAssertEqual(engine.snapshot.status, .playing)
        player.log = []
        return (engine, player)
    }

    private func run(_ engine: SessionEngine, _ seconds: Double) throws {
        for _ in 0..<Int(seconds * 2) {
            clock += 0.5
            _ = try engine.syncPlaybackProgress(coalescingWrites: true)
        }
    }

    private func start(_ snapshot: SessionSnapshot) -> PlaybackStartGaveUp.Start {
        .init(itemId: snapshot.itemId, status: snapshot.status, lastFailure: snapshot.lastFailure)
    }

    func testAFailureAfterTheStartSucceededIsToldAndReadsPaused() throws {
        let (engine, player) = try playing()
        let before = engine.snapshot
        player.start = .failed("The network connection was lost.")
        let after = try engine.syncPlaybackProgress()
        XCTAssertEqual(after.status, .paused)
        XCTAssertEqual(player.log, ["pause"])
        XCTAssertTrue(PlaybackStartGaveUp.justGaveUp(from: start(before), to: start(after)))
        XCTAssertEqual(PlaybackStartGaveUp.slotText(start(after), isMedia: true), "Audio stopped. Tap Play to try again.")
    }

    func testAStartTheEngineGivesUpOnIsStoppedInThePlayer() throws {
        let player = Player()
        player.start = .pending
        player.transport = .waiting
        let engine = engine(episode(), player)
        _ = try engine.startSession(itemId: "e")
        for _ in 0..<12 where engine.snapshot.status == .starting {
            clock += 6
            _ = try engine.syncPlaybackProgress()
        }
        XCTAssertEqual(engine.snapshot.status, .failed)
        XCTAssertEqual(player.log.last, "pause")
    }

    func testAStartThatExpiredLongAgoIsNotReplayedOnReturn() throws {
        let player = Player()
        player.start = .pending
        player.transport = .waiting
        let engine = engine(episode(), player)
        _ = try engine.startSession(itemId: "e")
        _ = try engine.syncPlaybackProgress()
        player.log = []
        clock += 3_600
        let after = try engine.syncPlaybackProgress()
        XCTAssertEqual(player.log, ["pause"])
        XCTAssertEqual(after.status, .paused)
        XCTAssertEqual(after.lastFailure, "playback_waited_out:app_was_away")
    }

    func testShortDropsSayNothing() throws {
        let (engine, player) = try playing()
        player.transport = .waiting
        try run(engine, 4)
        XCTAssertEqual(engine.snapshot.audioWait, .brief)
        player.transport = .playing
        try run(engine, 1)
        player.transport = .waiting
        try run(engine, 4)
        XCTAssertEqual(engine.snapshot.audioWait, .brief)
        XCTAssertEqual(player.log, [])
        XCTAssertNil(engine.takeEndedWait())
    }

    func testALongDropShowsThenHealsByItself() throws {
        let (engine, player) = try playing()
        player.transport = .waiting
        try run(engine, 90)
        XCTAssertEqual(engine.snapshot.status, .playing)
        XCTAssertEqual(engine.snapshot.audioWait, .shown)
        player.transport = .playing
        try run(engine, 0.5)
        XCTAssertNil(engine.snapshot.audioWait)
        XCTAssertEqual(player.log, [])
        let ended = engine.takeEndedWait()
        XCTAssertEqual(ended?.outcome, "sound")
        XCTAssertEqual(ended?.source, .stream)
        XCTAssertNil(engine.takeEndedWait(), "told once")
    }

    /// Test Desk on 81872c0e: after a skip into audio not yet loaded the words showed, vanished, and came back.
    func testAPlayerThatClaimsToPlayForAMomentWithAStillClockKeepsTheWords() throws {
        let (engine, player) = try playing()
        player.transport = .waiting
        try run(engine, 7)
        XCTAssertEqual(engine.snapshot.audioWait, .shown)
        player.transport = .playing
        player.frozen = true
        try run(engine, 1)
        XCTAssertEqual(engine.snapshot.audioWait, .shown, "nothing has sounded")
        player.transport = .waiting
        try run(engine, 0.5)
        XCTAssertEqual(engine.snapshot.audioWait, .shown, "the wait did not start again")
        player.transport = .playing // a claim that holds is believed, even with a clock that stays still
        try run(engine, 4)
        XCTAssertNil(engine.snapshot.audioWait)
    }

    func testSoundFoundByALateLookNearTheDeadlineIsNotStopped() throws {
        let (engine, player) = try playing()
        player.transport = .waiting
        try run(engine, 116)
        player.transport = .playing
        player.ms += 6_000 // sound came back, and the app was too busy to look for six seconds
        clock += 6
        _ = try engine.syncPlaybackProgress(coalescingWrites: true)
        XCTAssertEqual(engine.snapshot.status, .playing)
        XCTAssertNil(engine.snapshot.audioWait)
        XCTAssertEqual(player.log, [])
    }

    func testTheDeadlineStopsWithWordsAndPlayRetriesOnce() throws {
        let (engine, player) = try playing()
        player.transport = .waiting
        try run(engine, 119)
        let old = engine.snapshot
        try run(engine, 2)
        XCTAssertEqual(engine.snapshot.status, .paused)
        XCTAssertEqual(player.log, ["pause"])
        XCTAssertTrue(PlaybackStartGaveUp.justGaveUp(from: start(old), to: start(engine.snapshot)))
        try run(engine, 5)
        XCTAssertTrue(PlaybackStartGaveUp.isGivenUp(start(engine.snapshot)), "the words stay")
        XCTAssertEqual(engine.snapshot.currentMediaTimeMs, old.currentMediaTimeMs)
        XCTAssertEqual(engine.takeEndedWait()?.outcome, "gave_up")
        player.transport = .playing
        _ = try engine.togglePlayPause()
        XCTAssertEqual(engine.snapshot.status, .playing)
        XCTAssertFalse(PlaybackStartGaveUp.isGivenUp(start(engine.snapshot)))
        XCTAssertEqual(player.log, ["pause", "play"])
    }

    func testAnHourAwayMidWaitStopsAndPlaysNothing() throws {
        let (engine, player) = try playing()
        player.transport = .waiting
        try run(engine, 1)
        clock += 3_600
        _ = try engine.syncPlaybackProgress()
        XCTAssertEqual(engine.snapshot.status, .paused)
        XCTAssertEqual(player.log, ["pause"])
    }

    func testAFileOnThePhoneWaitsTenSeconds() throws {
        let (engine, player) = try playing(url: "file:///tmp/e.mp3")
        player.transport = .waiting
        try run(engine, 4)
        XCTAssertNil(engine.snapshot.audioWait, "only a stream is brief")
        try run(engine, 5)
        XCTAssertEqual(engine.snapshot.audioWait, .shown)
        try run(engine, 2)
        XCTAssertEqual(engine.snapshot.status, .paused)
    }

    func testTheListenersOwnPauseARecordingAndAnotherItemSayNothing() throws {
        for (name, act) in [
            ("pause", { (engine: SessionEngine) in _ = try engine.pause() }),
            ("recording", { engine in _ = try engine.beginInterjection(request: MarginCaptureRequest()) }),
            ("stop", { engine in _ = try engine.stopPlayback() })
        ] {
            let (engine, player) = try playing()
            player.transport = .waiting
            try run(engine, 20)
            try act(engine)
            XCTAssertNil(engine.snapshot.audioWait, name)
            XCTAssertFalse(PlaybackStartGaveUp.isGivenUp(start(engine.snapshot)), name)
        }
    }

    func testBackgroundTimeRunningOutEndsASilentWaitAndASilentStart() throws {
        let (engine, player) = try playing()
        player.transport = .waiting
        try run(engine, 1)
        XCTAssertEqual(engine.giveUpSilentPlayback(reason: "background_time_expired").status, .paused)
        XCTAssertEqual(player.log, ["pause"])
        player.start = .pending
        player.transport = .waiting
        player.log = []
        XCTAssertEqual(try engine.togglePlayPause().status, .starting)
        XCTAssertEqual(engine.giveUpSilentPlayback(reason: "background_time_expired").status, .paused)
        XCTAssertEqual(player.log, ["play", "pause"])
        XCTAssertTrue(PlaybackStartGaveUp.isStoppedMidPlay(start(engine.snapshot)))
        XCTAssertFalse(engine.snapshot.lastFailure!.hasPrefix("playback_start_failed:"), "a friend's Margins must not take over")
    }

    func testSoundThatHasBegunIsNotGivenUp() throws {
        let (engine, player) = try playing()
        XCTAssertEqual(engine.giveUpSilentPlayback(reason: "x").status, .playing)
        player.transport = .waiting
        try run(engine, 1)
        player.transport = .playing // the snapshot still says waiting
        XCTAssertEqual(engine.giveUpSilentPlayback(reason: "x").status, .playing)
        XCTAssertEqual(player.log, [])
    }

    func testStoppedAtAPlaceThatReadsAHundredPercentIsNotAFinish() {
        var playing = SessionSnapshot()
        playing.itemId = "e"
        playing.sessionId = "s"
        playing.status = .playing
        playing.currentPlaybackProgressPercent = 100
        var stopped = playing
        stopped.status = .paused
        XCTAssertTrue(FriendMarginsPlan.episodeEndReached(previous: playing, current: stopped), "an ordinary end")
        stopped.lastFailure = "playback_waited_out:playback_wait_timeout"
        XCTAssertTrue(stopped.stoppedByWaitOrFailure)
        XCTAssertFalse(FriendMarginsPlan.episodeEndReached(previous: playing, current: stopped))
    }

    func testTheWords() {
        let playing = PlaybackStartGaveUp.Start(itemId: "e", status: .playing, lastFailure: nil)
        let stopped = PlaybackStartGaveUp.Start(itemId: "e", status: .paused, lastFailure: "playback_failed:x")
        func slot(_ start: PlaybackStartGaveUp.Start, media: Bool = true, short: Bool = false, offline: Bool = false) -> String? {
            PlaybackStartGaveUp.slotText(start, isMedia: media, short: short, wait: .shown, offline: offline)
        }
        XCTAssertNil(PlaybackStartGaveUp.slotText(playing, isMedia: true, wait: .brief))
        XCTAssertNil(PlaybackStartGaveUp.slotText(playing, isMedia: true, anotherVoiceHasTransport: true, wait: .shown))
        XCTAssertEqual(slot(playing), "Waiting for audio…")
        XCTAssertEqual(slot(playing, short: true), "Waiting…")
        XCTAssertEqual(slot(playing, offline: true), "No signal. Waiting…")
        XCTAssertEqual(slot(playing, short: true, offline: true), "No signal")
        XCTAssertEqual(slot(playing, media: false), "Preparing voice…")
        XCTAssertEqual(slot(stopped), "Audio stopped. Tap Play to try again.")
        XCTAssertEqual(slot(stopped, short: true), "Audio stopped")
        XCTAssertEqual(slot(stopped, media: false), "Voice stopped making sound. Tap Play to try again.")
        XCTAssertEqual(PlaybackStartGaveUp.bannerMessage(stopped, isMedia: true), "The audio stopped, so nothing is playing.")
        XCTAssertEqual(PlaybackStartGaveUp.bannerMessage(stopped, isMedia: true, offline: true), "There's no signal, so playback stopped.")
        XCTAssertEqual(PlaybackStartGaveUp.bannerMessage(stopped, isMedia: false), PlaybackStartGaveUp.stallBannerMessage)
    }
}
