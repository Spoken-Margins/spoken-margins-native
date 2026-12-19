import Foundation
import XCTest
@testable import SessionKit

/// #6376: a quote link cues the episode at the quote and never plays it. The app used to start the item and pause it
/// straight after, which played a moment of audio, took the audio session from whatever the listener had playing, and
/// on a fresh install could start playback later, once the Terms were answered. `SessionEngine.pausedMediaSession` is the
/// session as a value; the app saves it off the main thread and opens it with `inspectSession`, as a launch restores one.
final class QuoteLinkCueTests: XCTestCase {
    private let profile = RuntimeCapabilityProfile(
        id: "phone", displayName: "Phone",
        capabilities: ["sync": ["canonical_persistence"], "playback": ["native_media"]]
    )

    private let episode = Item(
        id: "item-quote", title: "Episode", mediaType: TargetType.transcriptBackedMedia.rawValue, text: nil,
        externalReference: "https://example.com/episode", status: "ready", externalReferenceType: "url",
        media: ItemMedia(sourceType: .remoteStream, url: "https://cdn.example.com/episode.mp3", durationMs: 3_600_000)
    )

    private final class Player: AudioPlaybackClient {
        var events: [String] = []
        func prepareSpeechText(_ text: String) throws -> String { text }
        func play(targetId: String) throws { events.append("play") }
        func play(targetId: String, from charOffset: Int) throws { events.append("play") }
        func play(targetId: String, fromMediaTimeMs t: Int) throws { events.append("play@\(t)") }
        func pause() throws { events.append("pause") }
        func currentCharOffset() -> Int? { nil }
        func currentMediaTimeMs() -> Int? { nil }
    }

    func testTheCueOpensPausedAtThePlaceWithNoPlayerCallAndPlayStartsThere() throws {
        let player = Player()
        let repository = InMemorySessionRepository(items: [episode.id: episode])
        let engine = SessionEngine(profile: profile, repository: repository, audio: player)

        let session = try XCTUnwrap(SessionEngine.pausedMediaSession(for: episode, atMediaTimeMs: 754_000, now: Date()))
        XCTAssertEqual(session.currentTargetType, .transcriptBackedMedia)
        XCTAssertEqual(session.currentTargetId, "https://cdn.example.com/episode.mp3", "the target startSession would use")
        try repository.saveSession(session)

        let opened = try engine.inspectSession(sessionId: session.id)
        XCTAssertEqual(opened.status, .paused)
        XCTAssertEqual(opened.itemId, episode.id)
        XCTAssertEqual(player.events, [], "opening it plays nothing")

        let moved = try engine.stagePausedMediaPosition(toMediaTimeMs: 760_500)
        XCTAssertEqual(moved.status, .paused, "the finder's move keeps it paused")
        XCTAssertEqual(player.events, [])

        _ = try engine.resumePlayback()
        XCTAssertEqual(player.events, ["play@760500"], "the listener's Play starts at the quote")
    }

    func testAnItemWithoutAudioHasNoPausedMediaSession() {
        let article = Item(
            id: "item-article", title: "Article", mediaType: "article", text: "Some words.",
            externalReference: nil, status: "ready"
        )
        XCTAssertNil(SessionEngine.pausedMediaSession(for: article, atMediaTimeMs: 0, now: Date()))
    }
}
