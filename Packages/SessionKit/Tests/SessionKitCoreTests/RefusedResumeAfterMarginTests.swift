import XCTest
@testable import SessionKit

/// #7200: closing a recording or a written Margin ends it even when the player refuses to start again, as iOS does to a
/// Lock Screen command whose audio session it won't turn on (#2183). The item is left paused, the transport answers,
/// and a Margin the listener saved is kept once.
final class RefusedResumeAfterMarginTests: XCTestCase {
    private let profile = RuntimeCapabilityProfile(
        id: "phone-tablet-online", displayName: "Phone/Tablet Online",
        capabilities: [
            "sync": ["canonical_persistence"],
            "playback": ["realtime_tts", "native_media"],
            "interjection": ["record_audio", "capture_media_anchor", "capture_text_anchor"]
        ]
    )

    private let episode = Item(
        id: "item-episode", title: "Episode", mediaType: TargetType.transcriptBackedMedia.rawValue, text: nil,
        externalReference: "https://example.com/episode", status: "ready", externalReferenceType: "url",
        media: ItemMedia(sourceType: .remoteStream, url: "https://cdn.example.com/episode.mp3", durationMs: 4_740_000)
    )

    private final class Player: AudioPlaybackClient {
        var playing = false
        var refusesPlay = false
        private func start() throws {
            if refusesPlay { throw SessionKitError.invalidCommandForState("Session activation failed") }
            playing = true
        }
        func prepareSpeechText(_ text: String) throws -> String { text }
        func play(targetId: String) throws { try start() }
        func play(targetId: String, from charOffset: Int) throws { try start() }
        func play(targetId: String, fromMediaTimeMs: Int) throws { try start() }
        func pause() throws { playing = false }
        func stop() throws { playing = false }
        func currentCharOffset() -> Int? { nil }
        func currentMediaTimeMs() -> Int? { 600_000 }
        func currentPlaybackPosition() -> PlaybackPosition? {
            PlaybackPosition(mediaTimeMs: 600_000, durationMs: 4_740_000, anchorConfidence: .mediaTime)
        }
    }

    private final class Recorder: RecordingClient {
        func beginRecording() throws {}
        func cancelRecording() throws {}
        func finishRecording(audioRef: String?) throws -> String { "interjections/test.m4a" }
    }

    private func playing() throws -> (engine: SessionEngine, player: Player, repository: InMemorySessionRepository) {
        let player = Player()
        let repository = InMemorySessionRepository(items: [episode.id: episode])
        let engine = SessionEngine(profile: profile, repository: repository, audio: player, recorder: Recorder())
        _ = try engine.startSession(itemId: episode.id)
        XCTAssertTrue(player.playing)
        return (engine, player, repository)
    }

    private func assertLeftPaused(_ engine: SessionEngine, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(engine.snapshot.status, .paused, file: file, line: line)
        XCTAssertFalse(engine.snapshot.isRecording, file: file, line: line)
        XCTAssertNoThrow(try engine.pause(), "Pause is not refused", file: file, line: line)
        XCTAssertNoThrow(try engine.resumePlayback(), "Play is not refused", file: file, line: line)
    }

    func testCancellingARecording() throws {
        let (engine, player, _) = try playing()
        _ = try engine.beginInterjection(request: MarginCaptureRequest())
        XCTAssertEqual(engine.snapshot.status, .recording)
        player.refusesPlay = true

        XCTAssertNoThrow(try engine.cancelInterjection())

        player.refusesPlay = false
        assertLeftPaused(engine)
        XCTAssertTrue(player.playing, "Play starts it again once the player allows it")
    }

    func testSavingARecordingKeepsTheMarginOnce() throws {
        let (engine, player, repository) = try playing()
        _ = try engine.beginInterjection(request: MarginCaptureRequest())
        player.refusesPlay = true

        XCTAssertNoThrow(try engine.finishInterjection(audioRef: nil))

        let sessionId = try XCTUnwrap(engine.snapshot.sessionId)
        XCTAssertEqual(try repository.loadInterjections(sessionId: sessionId).map(\.audioPath), ["interjections/test.m4a"])
        player.refusesPlay = false
        assertLeftPaused(engine)
    }

    func testCancellingAWrittenMargin() throws {
        let (engine, player, _) = try playing()
        let capture = try engine.beginWrittenInterjection()
        player.refusesPlay = true

        XCTAssertNoThrow(try engine.cancelWrittenInterjection(captureId: capture.id))

        player.refusesPlay = false
        assertLeftPaused(engine)
    }

    func testSavingAWrittenMargin() throws {
        let (engine, player, _) = try playing()
        let capture = try engine.beginWrittenInterjection()
        player.refusesPlay = true

        XCTAssertNoThrow(try engine.saveWrittenInterjection(captureId: capture.id, text: "Check this"))

        player.refusesPlay = false
        assertLeftPaused(engine)
    }
}
