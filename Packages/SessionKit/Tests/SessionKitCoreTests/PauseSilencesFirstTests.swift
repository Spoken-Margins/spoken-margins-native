import Foundation
import XCTest
@testable import SessionKit

/// #7198: Pause silences the audio first and saves second, so a slow or failed save can neither delay nor cancel it.
final class PauseSilencesFirstTests: XCTestCase {
    private let profile = RuntimeCapabilityProfile(
        id: "phone-tablet-online", displayName: "Phone/Tablet Online",
        capabilities: ["sync": ["canonical_persistence"], "playback": ["realtime_tts", "native_media"]]
    )

    private let episode = Item(
        id: "item-episode", title: "Episode", mediaType: TargetType.transcriptBackedMedia.rawValue, text: nil,
        externalReference: "https://example.com/episode", status: "ready", externalReferenceType: "url",
        media: ItemMedia(sourceType: .remoteStream, url: "https://cdn.example.com/episode.mp3", durationMs: 4_740_000)
    )

    private final class Player: AudioPlaybackClient, @unchecked Sendable {
        private let lock = NSLock()
        private var sounding = false
        var playing: Bool {
            get { lock.withLock { sounding } }
            set { lock.withLock { sounding = newValue } }
        }
        var mediaTimeMs = 600_000
        func prepareSpeechText(_ text: String) throws -> String { text }
        func play(targetId: String) throws { playing = true }
        func play(targetId: String, from charOffset: Int) throws { playing = true }
        func play(targetId: String, fromMediaTimeMs t: Int) throws { playing = true; mediaTimeMs = t }
        func pause() throws { playing = false }
        func stop() throws { playing = false }
        func currentCharOffset() -> Int? { nil }
        func currentMediaTimeMs() -> Int? { mediaTimeMs }
        func currentPlaybackPosition() -> PlaybackPosition? {
            PlaybackPosition(mediaTimeMs: mediaTimeMs, durationMs: 4_740_000, anchorConfidence: .mediaTime)
        }
        func playbackStartStatus(targetId: String) -> PlaybackStartStatus { .confirmed }
    }

    /// A store that can fail its session saves (a full disk, a SQLite error) or hold one until told to go on.
    private final class Repository: InMemorySessionRepository, @unchecked Sendable {
        var failsSessionSaves = false
        var saveStarted: DispatchSemaphore?
        var saveMayReturn: DispatchSemaphore?
        override func saveSession(_ session: Session) throws {
            if failsSessionSaves { throw SessionKitError.invalidCommandForState("disk full") }
            if let saveStarted, let saveMayReturn {
                saveStarted.signal()
                _ = saveMayReturn.wait(timeout: .now() + 10)
            }
            try super.saveSession(session)
        }
    }

    private func playing() throws -> (SessionEngine, Player, Repository) {
        let audio = Player()
        let repository = Repository(items: [episode.id: episode])
        let engine = SessionEngine(profile: profile, repository: repository, audio: audio)
        _ = try engine.startSession(itemId: episode.id)
        _ = try engine.syncPlaybackProgress()
        XCTAssertTrue(audio.playing)
        return (engine, audio, repository)
    }

    private func savedPlace(_ engine: SessionEngine, _ repository: Repository) throws -> Int? {
        try repository.loadSession(id: try XCTUnwrap(engine.snapshot.sessionId))?.position.mediaTimeMs
    }

    func testPauseAndStopSilenceTheAudioAndShowPausedWhenTheSaveFails() throws {
        for command in [SessionEngine.pause, SessionEngine.stopPlayback] {
            let (engine, audio, repository) = try playing()
            repository.failsSessionSaves = true

            XCTAssertThrowsError(try command(engine)(), "the failed save is still reported")

            XCTAssertFalse(audio.playing, "the sound stops whatever the store does")
            XCTAssertEqual(engine.snapshot.status, .paused)
        }
    }

    func testTheSystemsPauseStillShowsPausedAndKeepsItsResumePointWhenTheSaveFails() throws {
        let (engine, audio, repository) = try playing()
        try audio.pause() // iOS silenced the player before the engine hears of it
        repository.failsSessionSaves = true

        XCTAssertThrowsError(try engine.reconcileSystemInitiatedPause())

        XCTAssertEqual(engine.snapshot.status, .paused)
        XCTAssertTrue(engine.isPausedBySystemInterruption)
    }

    func testAPlaceThatFailedToSaveIsSavedOnTheNextTry() throws {
        let (engine, audio, repository) = try playing()
        audio.mediaTimeMs = 900_000
        repository.failsSessionSaves = true
        XCTAssertThrowsError(try engine.pause())

        repository.failsSessionSaves = false
        try engine.saveHeldPlace() // what the app does as it leaves the foreground

        XCTAssertEqual(try savedPlace(engine, repository), 900_000)
    }

    func testTheAudioIsPausedWhileTheSaveIsStillWaiting() throws {
        let (engine, audio, repository) = try playing()
        audio.mediaTimeMs = 900_000
        let started = DispatchSemaphore(value: 0)
        let mayReturn = DispatchSemaphore(value: 0)
        repository.saveStarted = started
        repository.saveMayReturn = mayReturn
        let returned = expectation(description: "pause returned")
        nonisolated(unsafe) let blocked = engine // only this thread touches the engine until `returned`
        DispatchQueue.global().async {
            _ = try? blocked.pause()
            returned.fulfill()
        }

        XCTAssertEqual(started.wait(timeout: .now() + 10), .success, "the save began")
        let soundingWhileSaving = audio.playing
        mayReturn.signal()
        wait(for: [returned], timeout: 10)

        XCTAssertFalse(soundingWhileSaving, "sound first, storage second")
        XCTAssertEqual(try savedPlace(engine, repository), 900_000)
    }
}
