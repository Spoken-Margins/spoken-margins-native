import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitPersistence

/// Reproductions for the 2027-01-02 playback audit. NOT FOR MERGE AS IS: every test named `testFault…` states the
/// behaviour a listener should get and FAILS on `main` b9bc8032, which is the point: each one shows a fault that was
/// until now only read in the code. The fix for an issue takes its test from here. Tests named `testEdges…` pass and
/// record where a known, accepted rule puts its edges.
///
/// #7198 Pause saves before it silences · #7197 a tick walks the whole text · #7200 Cancel of a recording stuck ·
/// #7196 nothing said after a start succeeded, and a given-up start is never stopped · #4412 a paused item may take the
/// audio route, and the no-end fallback's edges · #2509 a main-thread save waits behind a background write.
final class PlaybackAuditReproductionTests: XCTestCase {
    private let profile = RuntimeCapabilityProfile(
        id: "phone-tablet-online", displayName: "Phone/Tablet Online",
        capabilities: [
            "sync": ["canonical_persistence"],
            "playback": ["realtime_tts", "native_media"],
            "interjection": ["record_audio", "capture_media_anchor", "capture_text_anchor"],
            "timeline": ["chapter_timing"]
        ]
    )

    private let episode = Item(
        id: "item-episode", title: "Episode", mediaType: TargetType.transcriptBackedMedia.rawValue, text: nil,
        externalReference: "https://example.com/episode", status: "ready", externalReferenceType: "url",
        media: ItemMedia(sourceType: .remoteStream, url: "https://cdn.example.com/episode.mp3", durationMs: 4_740_000)
    )

    private func article(characters: Int = 200) -> Item {
        let sentence = "The quick brown fox jumps over the lazy dog near the river bank. "
        let text = String(repeating: sentence, count: max(1, characters / sentence.count))
        return Item(id: "item-article", title: "Article", mediaType: "text", text: text, externalReference: nil, status: "ready")
    }

    /// One log shared by the player and the store, so a test can read the order things happened in.
    private final class Log { var events: [String] = [] }

    private final class Player: AudioPlaybackClient {
        let log: Log
        var playing = false
        var charOffset: Int?
        var mediaTimeMs: Int?
        var startStatus: PlaybackStartStatus = .confirmed
        var playThrows = false
        init(log: Log) { self.log = log }
        func prepareSpeechText(_ text: String) throws -> String { text }
        private func start() throws {
            if playThrows { throw SessionKitError.invalidCommandForState("Session activation failed") }
            playing = true
            log.events.append("play")
        }
        func play(targetId: String) throws { try start() }
        func play(targetId: String, from charOffset: Int) throws { try start(); self.charOffset = charOffset }
        func play(targetId: String, fromMediaTimeMs t: Int) throws { try start(); mediaTimeMs = t }
        func pause() throws { playing = false; log.events.append("pause") }
        func stop() throws { playing = false; log.events.append("stop") }
        func currentCharOffset() -> Int? { charOffset }
        func currentMediaTimeMs() -> Int? { mediaTimeMs }
        func currentPlaybackPosition() -> PlaybackPosition? {
            if let mediaTimeMs { return PlaybackPosition(mediaTimeMs: mediaTimeMs, durationMs: 4_740_000, anchorConfidence: .mediaTime) }
            return charOffset.map { PlaybackPosition(textStart: $0, textEnd: $0 + 1, anchorConfidence: .textRange) }
        }
        func playbackStartStatus(targetId: String) -> PlaybackStartStatus { startStatus }
    }

    private final class Recorder: RecordingClient {
        func beginRecording() throws {}
        func cancelRecording() throws {}
        func finishRecording(audioRef: String?) throws -> String { "interjections/test.m4a" }
    }

    /// A store that can be told to fail its session saves (a full disk, a SQLite error) and that logs each save.
    private final class Repository: InMemorySessionRepository, @unchecked Sendable {
        var log: Log?
        var failsSessionSaves = false
        override func saveSession(_ session: Session) throws {
            if failsSessionSaves { throw SessionKitError.invalidCommandForState("disk full") }
            log?.events.append("save")
            try super.saveSession(session)
        }
    }

    private struct Rig {
        let engine: SessionEngine
        let audio: Player
        let repository: Repository
        let log: Log
    }

    private var clock = Date(timeIntervalSince1970: 1_800_000_000)
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "audit-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    private func rig(_ item: Item, startStatus: PlaybackStartStatus = .confirmed) throws -> Rig {
        let log = Log()
        let audio = Player(log: log)
        audio.startStatus = startStatus
        if item.id == episode.id { audio.mediaTimeMs = 600_000 }
        let repository = Repository(items: [item.id: item])
        let engine = SessionEngine(
            profile: profile, repository: repository, audio: audio, recorder: Recorder(),
            playbackStartTimeout: 10, now: { [unowned self] in self.clock }
        )
        engine.recordingDraftJournal = RecordingDraftJournal(directory: RecordingDraftJournal.standardDirectory(applicationSupport: directory))
        _ = try engine.startSession(itemId: item.id)
        repository.log = log
        log.events.removeAll()
        return Rig(engine: engine, audio: audio, repository: repository, log: log)
    }

    // MARK: #7198 Pause saves before it silences the audio

    func testFault7198_PauseSilencesTheAudioEvenWhenTheSaveFails() throws {
        let rig = try rig(episode)
        XCTAssertTrue(rig.audio.playing, "the rig starts with the episode playing")
        rig.repository.failsSessionSaves = true

        _ = try? rig.engine.pause()

        XCTAssertFalse(rig.audio.playing, "the listener tapped Pause: the sound stops whatever the store does")
    }

    func testFault7198_PauseSilencesTheAudioBeforeItSaves() throws {
        let rig = try rig(episode)

        _ = try rig.engine.pause()

        let pause = try XCTUnwrap(rig.log.events.firstIndex(of: "pause"))
        let save = try XCTUnwrap(rig.log.events.firstIndex(of: "save"))
        XCTAssertLessThan(pause, save, "sound first, storage second: \(rig.log.events)")
    }

    // MARK: #7197 each progress tick walks the whole text

    private func secondsPerTick(characters: Int) throws -> Double {
        let item = article(characters: characters)
        let rig = try rig(item)
        rig.audio.charOffset = (item.text?.count ?? 0) / 2
        _ = try rig.engine.syncPlaybackProgress(coalescingWrites: true) // warm
        let ticks = 20
        let started = Date()
        for _ in 0..<ticks { _ = try rig.engine.syncPlaybackProgress(coalescingWrites: true) }
        return Date().timeIntervalSince(started) / Double(ticks)
    }

    func testFault7197_ATickCostsAboutTheSameHoweverLongTheTextIs() throws {
        let short = try secondsPerTick(characters: 10_000)
        let paper = try secondsPerTick(characters: 60_000)
        let book = try secondsPerTick(characters: 500_000)
        print(String(format: "AUDIT tick ms: 10k=%.2f 60k=%.2f 500k=%.2f", short * 1000, paper * 1000, book * 1000))
        XCTAssertLessThan(book, max(short, 0.000_2) * 8, "a tick in a book costs \(Int(book / short)) times a tick in an article")
    }

    // MARK: #7200 Cancel of a recording when the item cannot resume

    func testFault7200_CancellingARecordingLeavesTheRecordingStateEvenWhenTheItemCannotResume() throws {
        let rig = try rig(episode)
        _ = try rig.engine.beginInterjection(request: MarginCaptureRequest())
        XCTAssertEqual(rig.engine.snapshot.status, .recording)
        rig.audio.playThrows = true // the session is refused, as in the background (#2183)

        _ = try? rig.engine.cancelInterjection()

        XCTAssertNotEqual(rig.engine.snapshot.status, .recording, "no recorder is running: the screen must not say Recording")
        XCTAssertNoThrow(try rig.engine.pause(), "Pause is not refused after a Cancel")
    }

    // MARK: #7196 after a start succeeded the app has nothing to say, and a given-up start is never stopped

    private func start(_ snapshot: SessionSnapshot) -> PlaybackStartGaveUp.Start {
        .init(itemId: snapshot.itemId, status: snapshot.status, lastFailure: snapshot.lastFailure)
    }

    func testFault7196_AFailureAfterTheStartSucceededIsToldToTheListener() throws {
        let rig = try rig(episode)
        let before = try rig.engine.syncPlaybackProgress()
        XCTAssertEqual(before.status, .playing)

        rig.audio.startStatus = .failed("The network connection was lost.") // the stream died mid-episode
        let after = try rig.engine.syncPlaybackProgress()

        XCTAssertEqual(after.status, .failed, "the engine does see it: \(after.lastFailure ?? "nil")")
        XCTAssertTrue(
            PlaybackStartGaveUp.justGaveUp(from: start(before), to: start(after)) || PlaybackStartGaveUp.isGivenUp(start(after)),
            "the only words the app has for a failed player answer a failed START; this one says nothing"
        )
    }

    func testFault7196_AStartTheEngineGivesUpOnIsStoppedInThePlayer() throws {
        let rig = try rig(article(), startStatus: .pending)
        XCTAssertEqual(rig.engine.snapshot.status, .starting)
        _ = try rig.engine.syncPlaybackProgress() // first pending observation sets the deadline

        var snapshot = rig.engine.snapshot
        for _ in 0..<6 where snapshot.status == .starting {
            clock = clock.addingTimeInterval(11)
            snapshot = try rig.engine.syncPlaybackProgress()
        }

        XCTAssertEqual(snapshot.status, .failed, "the engine gave the start up")
        XCTAssertFalse(rig.audio.playing, "the screen says it failed, so the player must not still be asked to play: \(rig.log.events)")
    }

    func testFault_AStreamStartThatExpiredLongAgoIsNotReplayedOnReturn() throws {
        // The app was suspended with a start pending and comes back an hour later (CON-3 in the audit).
        let rig = try rig(episode, startStatus: .pending)
        _ = try rig.engine.syncPlaybackProgress()
        rig.log.events.removeAll()

        clock = clock.addingTimeInterval(3_600)
        _ = try rig.engine.syncPlaybackProgress()

        XCTAssertFalse(rig.log.events.contains("play"), "an hour-old start is asked of the player again: \(rig.log.events)")
    }

    // MARK: #4412 a paused item and the audio route; the no-end fallback's edges

    func testFault4412_APausedItemNeverTakesTheAudioRoute() {
        // Another app has interrupted us and is not sounding yet (dictation starting, a player still loading).
        XCTAssertFalse(
            PausedItemRoutePolicy.mayTakeRoute(itemIsPlaying: false, otherAudioIsPlaying: false),
            "a paused item has nothing to play; asking for the session back stops the other app's start"
        )
    }

    private typealias Reading = InterruptionBackgroundHold.OtherAudio
    private static let quiet = Reading(isPlaying: false, secondaryShouldBeSilenced: false)
    private static let sound = Reading(isPlaying: true, secondaryShouldBeSilenced: true)

    /// Plays one foreign sound of `seconds`, then quiet, into the real hold at the app's own 0.25 s poll, with no "ended"
    /// from iOS. Returns when it resumed, in seconds after the interruption began, or nil.
    @MainActor
    private func resumeTime(afterForeignSound seconds: Double, thenQuietFor quiet: Double = 30, gapAt: Double? = nil, gap: Double = 0) -> Double? {
        let poll = 0.25
        let began = Date(timeIntervalSince1970: 50_000)
        var now = began
        var pending: [(due: Date, work: @MainActor () -> Void)] = []
        var current = Self.quiet
        var resumedAt: Double?
        let hold = InterruptionBackgroundHold(
            begin: { _, _ in {} }, record: { _, _ in }, now: { now },
            otherAudioWatch: .init(probe: { current }, activate: { nil }, pollInterval: poll),
            schedule: { delay, work in pending.append((now.addingTimeInterval(delay), work)) }
        )
        hold.interruptionBegan(resumeWhenOtherAudioStops: { if resumedAt == nil { resumedAt = now.timeIntervalSince(began) } })
        var t = 0.0
        while t < seconds + quiet, resumedAt == nil {
            t += poll
            let inGap = gapAt.map { t > $0 && t <= $0 + gap } ?? false
            current = (t <= seconds && !inGap) ? Self.sound : Self.quiet
            now = began.addingTimeInterval(t)
            while let index = pending.firstIndex(where: { $0.due <= now }) { pending.remove(at: index).work() }
        }
        return resumedAt
    }

    @MainActor
    func testEdges4412_WhereTheNoEndFallbackResumesOverAnotherAppsSound() {
        var lines: [String] = []
        for seconds in [0.5, 1.0, 1.25, 1.5, 2.0, 5.0, 10.0, 13.0, 13.5, 13.75, 14.0, 20.0] {
            let resumed = resumeTime(afterForeignSound: seconds)
            lines.append("\(seconds) s sound -> " + (resumed.map { String(format: "resume at %.2f s", $0) } ?? "stays paused"))
        }
        let gap = resumeTime(afterForeignSound: 12, gapAt: 3, gap: 1.5)
        lines.append("3 s sound, 1.5 s gap, sound on -> " + (gap.map { String(format: "resume at %.2f s", $0) } ?? "stays paused"))
        print("AUDIT hold edges:\n" + lines.joined(separator: "\n"))
        XCTAssertNil(resumeTime(afterForeignSound: 0.5), "a tone stays paused")
        XCTAssertNotNil(resumeTime(afterForeignSound: 5), "a 5 s clip in another app, no end from iOS: we take the sound back")
        XCTAssertNil(resumeTime(afterForeignSound: 20), "past the 15 s window it stays paused")
    }

    // MARK: #2509 a main-thread save waits behind a background write

    func testFault2509_ASessionSaveDoesNotWaitBehindAnotherThreadsWrite() throws {
        let store = try SQLiteSessionStore(path: directory.appendingPathComponent("library.sqlite").path)
        let item = article()
        try store.saveItem(item)
        let engine = SessionEngine(profile: profile, repository: store, audio: Player(log: Log()))
        _ = try engine.startSession(itemId: item.id)
        let session = try XCTUnwrap(try store.loadSession(id: try XCTUnwrap(engine.snapshot.sessionId)))

        let holding = expectation(description: "the background write holds the store")
        let done = expectation(description: "the background write ends")
        DispatchQueue.global().async {
            try? store.withSessionTransaction { // any long background write: a packet re-import, prepared-audio assembly
                holding.fulfill()
                Thread.sleep(forTimeInterval: 1.0)
            }
            done.fulfill()
        }
        wait(for: [holding], timeout: 5)
        let started = Date()
        try store.saveSession(session) // what Pause and the 5 s progress write do, on the main thread
        let waited = Date().timeIntervalSince(started)
        wait(for: [done], timeout: 5)

        print(String(format: "AUDIT store wait: %.2f s behind a 1.0 s background write", waited))
        XCTAssertLessThan(waited, 0.25, "the main thread waited \(waited) s for a background write to finish")
    }
}
