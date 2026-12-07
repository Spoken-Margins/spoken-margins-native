import Foundation
import XCTest
@testable import SessionKit

/// #5905: a text start whose voice never made sound went from "Preparing voice…" back to Play and the title, with no
/// message, after the engine's start cap. These drive the real engine with a client that keeps rendering and never
/// sounds, and check that the give-up is seen, in words, once the cap passes, and not before.
final class PlaybackStartGaveUpTests: XCTestCase {
    func testAStartThatNeverRendersEndsWithTheGiveUpWordsAfterTheCap() throws {
        let audio = NeverRendersAudioClient()
        var now = Date(timeIntervalSince1970: 1_000)
        let engine = SessionEngine(
            profile: phonePlaybackProfile(),
            repository: InMemorySessionRepository(items: [
                "article": Item(id: "article", title: "Article", mediaType: "text", text: "One. Two.", externalReference: nil, status: "ready")
            ]),
            audio: audio,
            playbackStartTimeout: 10,
            now: { now }
        )

        var previous = Self.start(try engine.startSession(itemId: "article"))
        XCTAssertEqual(previous.status, .starting)
        XCTAssertEqual(PlaybackStartGaveUp.slotText(previous, isMedia: false), "Preparing voice…")

        var gaveUpAt: TimeInterval?
        var announcements = 0
        for second in 1...70 {
            now = Date(timeIntervalSince1970: 1_000 + TimeInterval(second))
            let current = Self.start(try engine.syncPlaybackProgress())
            if PlaybackStartGaveUp.justGaveUp(from: previous, to: current) { announcements += 1 }
            if gaveUpAt == nil, current.status != .starting {
                gaveUpAt = TimeInterval(second)
            }
            if gaveUpAt == nil {
                // Only slow: still rendering inside the cap, so the waiting words stay.
                XCTAssertEqual(PlaybackStartGaveUp.slotText(current, isMedia: false), "Preparing voice…", "at \(second) s")
                XCTAssertFalse(PlaybackStartGaveUp.isGivenUp(current))
            }
            previous = current
        }

        let ended = try XCTUnwrap(gaveUpAt, "the start never ended")
        XCTAssertGreaterThanOrEqual(ended, 40, "a start still rendering keeps waiting up to the cap (timeout × 4)")
        XCTAssertEqual(previous.status, .failed)
        XCTAssertTrue(PlaybackStartGaveUp.isGivenUp(previous))
        XCTAssertEqual(announcements, 1, "the banner is announced once, on the change, not on every later snapshot")
        XCTAssertEqual(PlaybackStartGaveUp.slotText(previous, isMedia: false), "Voice didn't start. Tap Play to try again.")
        XCTAssertEqual(PlaybackStartGaveUp.slotText(previous, isMedia: false, short: true), "Voice didn't start")
        XCTAssertEqual(PlaybackStartGaveUp.bannerMessage(isMedia: false), "The voice didn't start, so nothing is playing.")

        // Play again: a new attempt shows the waiting words, not the old failure.
        let retried = Self.start(try engine.resumePlayback())
        XCTAssertEqual(retried.status, .starting)
        XCTAssertEqual(PlaybackStartGaveUp.slotText(retried, isMedia: false), "Preparing voice…")
        XCTAssertFalse(PlaybackStartGaveUp.justGaveUp(from: previous, to: retried))

        // That attempt plays: the failure is forgotten and the slot goes back to the title.
        audio.startStatus = .confirmed
        now = now.addingTimeInterval(1)
        let playing = Self.start(try engine.syncPlaybackProgress())
        XCTAssertEqual(playing.status, .playing)
        XCTAssertNil(PlaybackStartGaveUp.slotText(playing, isMedia: false))
    }

    func testTheRuleTable() {
        typealias S = PlaybackStartGaveUp.Start
        let failure = "playback_start_failed:playback_start_timeout"
        let starting = S(itemId: "a", status: .starting, lastFailure: nil)
        let failed = S(itemId: "a", status: .failed, lastFailure: failure)

        XCTAssertTrue(PlaybackStartGaveUp.justGaveUp(from: starting, to: failed))
        // A failure on another item, a mid-play failure, an older failed state, or no item is not this start giving up.
        XCTAssertFalse(PlaybackStartGaveUp.justGaveUp(from: S(itemId: "b", status: .starting, lastFailure: nil), to: failed))
        XCTAssertFalse(PlaybackStartGaveUp.justGaveUp(from: starting, to: S(itemId: "a", status: .failed, lastFailure: "playback_failed:x")))
        XCTAssertFalse(PlaybackStartGaveUp.justGaveUp(from: failed, to: failed))
        XCTAssertFalse(PlaybackStartGaveUp.justGaveUp(from: S(itemId: nil, status: .starting, lastFailure: nil), to: S(itemId: nil, status: .failed, lastFailure: failure)))
        // A paused start that was never failed, or a listener's ordinary pause, says nothing.
        XCTAssertNil(PlaybackStartGaveUp.slotText(S(itemId: "a", status: .paused, lastFailure: nil), isMedia: false))
        XCTAssertNil(PlaybackStartGaveUp.slotText(S(itemId: "a", status: .idle, lastFailure: nil), isMedia: true))
        // A failed player that something then paused (a review, a recording) is something else now: no claim.
        XCTAssertNil(PlaybackStartGaveUp.slotText(S(itemId: "a", status: .paused, lastFailure: failure), isMedia: true))
        XCTAssertEqual(PlaybackStartGaveUp.slotText(S(itemId: "a", status: .failed, lastFailure: failure), isMedia: true),
                       "Audio didn't load. Tap Play to try again.")
        XCTAssertEqual(PlaybackStartGaveUp.slotText(S(itemId: "a", status: .starting, lastFailure: failure), isMedia: true), "Loading audio…")
        // A Margin moment between voices lets the source start again: its silent start keeps the waiting words, and a
        // give-up then is told. Only while a Margin's voice (or a recording) has Play do the give-up words stand down.
        XCTAssertEqual(PlaybackStartGaveUp.slotText(starting, isMedia: false, anotherVoiceHasTransport: true), "Preparing voice…")
        XCTAssertNil(PlaybackStartGaveUp.slotText(failed, isMedia: false, anotherVoiceHasTransport: true))
        XCTAssertFalse(PlaybackStartGaveUp.isGivenUp(failed, anotherVoiceHasTransport: true))
        XCTAssertTrue(PlaybackStartGaveUp.isGivenUp(failed, anotherVoiceHasTransport: false))
    }

    // #5926: the on-device voice pauses itself when its player makes no sound and nothing can read on. The engine
    // reads paused, with the reason kept only while that pause lasts, and the words are the stall's own.
    func testTheVoicesStallPauseReadsPausedAndIsToldOnceUntilPlayAgain() throws {
        let audio = NeverRendersAudioClient()
        audio.startStatus = .confirmed
        let engine = makeEngine(audio: audio)
        let playing = Self.start(try engine.startSession(itemId: "article"))
        XCTAssertTrue(playing.status.isPlaybackActive)

        // Only a paused session takes the reason: the app pauses first, as for an interruption, then says why.
        XCTAssertEqual(Self.start(engine.markStalledPause(reason: "on_device_voice_silent")), playing, "nothing while playing")
        let paused = Self.start(try engine.reconcileSystemInitiatedPause())
        XCTAssertTrue(engine.isPausedBySystemInterruption)
        XCTAssertFalse(PlaybackStartGaveUp.justGaveUp(from: playing, to: paused), "a plain pause says nothing")
        let stalled = Self.start(engine.markStalledPause(reason: "on_device_voice_silent"))
        XCTAssertFalse(engine.isPausedBySystemInterruption, "no interruption resume waits for a stall")
        XCTAssertEqual(stalled.status, .paused, "the control shows Play, not Pause")
        XCTAssertEqual(stalled.lastFailure, "playback_stalled:on_device_voice_silent")
        XCTAssertTrue(PlaybackStartGaveUp.justGaveUp(from: paused, to: stalled), "the banner is announced on the change")
        XCTAssertTrue(PlaybackStartGaveUp.isStalled(stalled))
        XCTAssertEqual(PlaybackStartGaveUp.slotText(stalled, isMedia: false), "Voice stopped making sound. Tap Play to try again.")
        XCTAssertEqual(PlaybackStartGaveUp.slotText(stalled, isMedia: false, short: true), "Voice stopped")
        XCTAssertEqual(PlaybackStartGaveUp.bannerMessage(stalled, isMedia: false), "The voice stopped making sound, so playback paused.")
        XCTAssertNil(PlaybackStartGaveUp.slotText(stalled, isMedia: false, anotherVoiceHasTransport: true), "a Margin's voice has Play")

        // Later snapshots of the same pause keep the words and don't announce again.
        let later = Self.start(try engine.syncPlaybackProgress())
        XCTAssertEqual(later.status, .paused)
        XCTAssertTrue(PlaybackStartGaveUp.isStalled(later), "the reason holds while the pause lasts")
        XCTAssertFalse(PlaybackStartGaveUp.justGaveUp(from: stalled, to: later))

        // Play (the Retry) plays from the kept place and forgets the stall.
        let resumed = Self.start(try engine.resumePlayback())
        XCTAssertTrue(resumed.status.isPlaybackActive)
        XCTAssertNil(resumed.lastFailure, "a play is something else happening")
        XCTAssertNotEqual(PlaybackStartGaveUp.slotText(resumed, isMedia: false), "Voice stopped making sound. Tap Play to try again.")

        // The listener's own pause afterwards says nothing.
        let listenerPause = Self.start(try engine.pause())
        XCTAssertEqual(listenerPause.status, .paused)
        XCTAssertNil(PlaybackStartGaveUp.slotText(listenerPause, isMedia: false))
        XCTAssertFalse(PlaybackStartGaveUp.justGaveUp(from: resumed, to: listenerPause))
    }

    func testAStallPauseIsForgottenWhenTheListenerPausesOrStops() throws {
        for command in ["pause", "stop"] {
            let audio = NeverRendersAudioClient()
            audio.startStatus = .confirmed
            let engine = makeEngine(audio: audio)
            _ = try engine.startSession(itemId: "article")
            _ = try engine.reconcileSystemInitiatedPause()
            XCTAssertTrue(PlaybackStartGaveUp.isStalled(Self.start(engine.markStalledPause(reason: "on_device_voice_silent"))))
            let after = Self.start(command == "pause" ? try engine.pause() : try engine.stopPlayback())
            XCTAssertFalse(PlaybackStartGaveUp.isStalled(after), "\(command): \(after)")
            XCTAssertNil(PlaybackStartGaveUp.slotText(after, isMedia: false), command)
        }
    }

    // The stall event hops to the main actor; a progress tick can show the client's pause first. The engine still takes
    // the stall's reason from a paused snapshot, and that is the moment it is told.
    func testAStallReconciledAfterTheSnapshotAlreadyReadPausedIsStillTold() throws {
        let audio = NeverRendersAudioClient()
        audio.startStatus = .confirmed
        let engine = makeEngine(audio: audio)
        _ = try engine.startSession(itemId: "article")
        let alreadyPaused = Self.start(try engine.pause())
        XCTAssertEqual(alreadyPaused.status, .paused)
        let stalled = Self.start(engine.markStalledPause(reason: "on_device_voice_silent"))
        XCTAssertTrue(PlaybackStartGaveUp.isStalled(stalled))
        XCTAssertTrue(PlaybackStartGaveUp.justGaveUp(from: alreadyPaused, to: stalled))
    }

    // `lastFailure` keeps unrelated failures through later play (a Margin's failed transcription, an unreachable
    // provider). A pause a tick already showed with one of those is still the stall's, so it still takes the reason and
    // is told (audit of 15ee310).
    func testAStallAfterAnUnrelatedFailureIsStillTold() throws {
        typealias S = PlaybackStartGaveUp.Start
        for leftover in [nil, "transcription_failed:x", "ai_provider_unreachable", "playback_anchor_rollback_failed"] {
            let paused = S(itemId: "a", status: .paused, lastFailure: leftover)
            XCTAssertTrue(PlaybackStartGaveUp.stallPauseNeedsReason(paused), "\(leftover ?? "nil")")
            let stalled = S(itemId: "a", status: .paused, lastFailure: "playback_stalled:on_device_voice_silent")
            XCTAssertTrue(PlaybackStartGaveUp.justGaveUp(from: paused, to: stalled), "\(leftover ?? "nil")")
        }
        // Already told, or not paused: nothing to add.
        XCTAssertFalse(PlaybackStartGaveUp.stallPauseNeedsReason(S(itemId: "a", status: .paused, lastFailure: "playback_stalled:on_device_voice_silent")))
        XCTAssertFalse(PlaybackStartGaveUp.stallPauseNeedsReason(S(itemId: "a", status: .playing, lastFailure: nil)))
        XCTAssertFalse(PlaybackStartGaveUp.stallPauseNeedsReason(S(itemId: "a", status: .failed, lastFailure: "playback_start_failed:x")))

        // The engine replaces the leftover with the stall's reason.
        let audio = NeverRendersAudioClient()
        audio.startStatus = .confirmed
        let repository = InMemorySessionRepository(items: [
            "article": Item(id: "article", title: "Article", mediaType: "text", text: "One. Two.", externalReference: nil, status: "ready")
        ])
        let engine = SessionEngine(profile: phonePlaybackProfile(), repository: repository, audio: audio, playbackStartTimeout: 10)
        let sessionId = try XCTUnwrap(try engine.startSession(itemId: "article").sessionId)
        let margin = Interjection(id: "margin-offline", itemId: "article", sessionId: sessionId, targetType: .item, targetId: "article", createdAt: Date(), roughPercent: 10, anchor: Anchor(anchorType: .text, startChar: 0, endChar: 1, anchorBefore: "", anchorAfter: "One."), audioPath: "margin.m4a", audioStatus: "saved", transcriptionStatus: "pending", transcript: nil, cleanedTranscript: nil, displayText: nil, status: "active")
        try repository.saveInterjection(margin)
        _ = try engine.transcriptionFailed(interjectionId: margin.id, sessionId: sessionId, error: "offline")
        let paused = Self.start(try engine.reconcileSystemInitiatedPause())
        XCTAssertEqual(paused.status, .paused)
        XCTAssertNotNil(paused.lastFailure)
        XCTAssertTrue(PlaybackStartGaveUp.stallPauseNeedsReason(paused))
        let stalled = Self.start(engine.markStalledPause(reason: "on_device_voice_silent"))
        XCTAssertTrue(PlaybackStartGaveUp.isStalled(stalled))
        XCTAssertTrue(PlaybackStartGaveUp.justGaveUp(from: paused, to: stalled))
    }

    func testTheStallRuleTable() {
        typealias S = PlaybackStartGaveUp.Start
        let stall = "playback_stalled:on_device_voice_silent"
        let paused = S(itemId: "a", status: .paused, lastFailure: stall)
        // From playing or a silent start, on the same item: told once.
        XCTAssertTrue(PlaybackStartGaveUp.justGaveUp(from: S(itemId: "a", status: .playing, lastFailure: nil), to: paused))
        XCTAssertTrue(PlaybackStartGaveUp.justGaveUp(from: S(itemId: "a", status: .starting, lastFailure: nil), to: paused))
        // A progress tick showed the client's pause first (no reason yet): the reason's arrival is still the moment.
        XCTAssertTrue(PlaybackStartGaveUp.justGaveUp(from: S(itemId: "a", status: .paused, lastFailure: nil), to: paused))
        // Another item, the same stall again, or no item: not a new stall.
        XCTAssertFalse(PlaybackStartGaveUp.justGaveUp(from: S(itemId: "b", status: .playing, lastFailure: nil), to: paused))
        XCTAssertFalse(PlaybackStartGaveUp.justGaveUp(from: paused, to: paused))
        XCTAssertFalse(PlaybackStartGaveUp.isGivenUp(S(itemId: nil, status: .paused, lastFailure: stall)))
        // The stall reason only counts on a pause; a start's failure prefix on a pause still says nothing.
        XCTAssertFalse(PlaybackStartGaveUp.isStalled(S(itemId: "a", status: .failed, lastFailure: stall)))
        XCTAssertFalse(PlaybackStartGaveUp.isStalled(S(itemId: "a", status: .playing, lastFailure: stall)))
        XCTAssertNil(PlaybackStartGaveUp.slotText(S(itemId: "a", status: .paused, lastFailure: "playback_start_failed:x"), isMedia: false))
        // A start's give-up keeps its own words and banner.
        let failed = S(itemId: "a", status: .failed, lastFailure: "playback_start_failed:playback_start_timeout")
        XCTAssertEqual(PlaybackStartGaveUp.bannerMessage(failed, isMedia: false), "The voice didn't start, so nothing is playing.")
        XCTAssertEqual(PlaybackStartGaveUp.bannerMessage(failed, isMedia: true), "The audio didn't load, so nothing is playing.")
    }

    private func makeEngine(audio: NeverRendersAudioClient) -> SessionEngine {
        SessionEngine(
            profile: phonePlaybackProfile(),
            repository: InMemorySessionRepository(items: [
                "article": Item(id: "article", title: "Article", mediaType: "text", text: "One. Two.", externalReference: nil, status: "ready")
            ]),
            audio: audio,
            playbackStartTimeout: 10
        )
    }

    private static func start(_ snapshot: SessionSnapshot) -> PlaybackStartGaveUp.Start {
        .init(itemId: snapshot.itemId, status: snapshot.status, lastFailure: snapshot.lastFailure)
    }

    private func phonePlaybackProfile() -> RuntimeCapabilityProfile {
        RuntimeCapabilityProfile(
            id: "phone-tablet-online",
            displayName: "Phone / Tablet Online",
            capabilities: [
                "playback": ["realtime_tts"],
                "interjection": ["record_audio", "capture_text_anchor"],
                "sync": ["canonical_persistence"]
            ]
        )
    }
}

/// A voice that is always still rendering and never makes a sound, until a test confirms it.
private final class NeverRendersAudioClient: AudioPlaybackClient {
    var startStatus: PlaybackStartStatus = .pending

    func prepareSpeechText(_ text: String) throws -> String { SpeechTextNormalizer.normalize(text) }
    func play(targetId: String) throws {}
    func play(targetId: String, fromMediaTimeMs mediaTimeMs: Int) throws {}
    func pause() throws {}
    func stop() throws {}
    func currentCharOffset() -> Int? { nil }
    func currentRecoveryCharOffset() -> Int? { nil }
    func currentMediaTimeMs() -> Int? { nil }
    func currentPlaybackDurationMs() -> Int? { nil }
    func currentPlaybackPosition() -> PlaybackPosition? { nil }
    func isPlaybackComplete(targetId: String) -> Bool { false }
    func playbackStartStatus(targetId: String) -> PlaybackStartStatus { startStatus }
    func isAwaitingRenderedAudio(targetId: String) -> Bool { startStatus == .pending }
    func playbackTransportState(targetId: String) -> PlaybackTransportState? { nil }
    func setRemoteCommandHandlingEnabled(_ enabled: Bool) {}
}
