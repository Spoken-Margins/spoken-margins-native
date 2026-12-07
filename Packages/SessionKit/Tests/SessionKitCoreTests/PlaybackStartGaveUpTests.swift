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
