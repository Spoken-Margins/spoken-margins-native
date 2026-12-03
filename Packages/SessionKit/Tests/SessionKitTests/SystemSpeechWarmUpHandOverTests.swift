import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitAudio
#if canImport(AVFoundation)
import AVFoundation

/// The real system-speech client with a cold engine (#5620). Its first `play` froze the app ~25 s because `speak` waited
/// on the engine's load on the main thread. Now `play` returns at once with the start pending, hands the utterances
/// over only after the warm-up answers, and drops them if a pause, stop or newer start came first. The test owns the
/// warm-up and the hop back, so nothing is spoken and nothing waits on the clock.
final class SystemSpeechWarmUpHandOverTests: XCTestCase {
    private final class ColdEngine: @unchecked Sendable {
        let lock = NSLock()
        var finishLoad: (@Sendable () -> Void)?
        var delivered: [@Sendable () -> Void] = []
        let loadStarted = XCTestExpectation(description: "the warm-up started loading")
        let cap: TimeInterval

        init(cap: TimeInterval = 3_600) { self.cap = cap }

        lazy var warmUp = SpeechEngineWarmUp(
            cap: cap,
            queue: DispatchQueue(label: "test.system-speech-warmup"),
            deliver: { [unowned self] body in lock.withLock { delivered.append(body) } },
            work: { [unowned self] done in
                lock.withLock { finishLoad = done }
                loadStarted.fulfill()
            }
        )

        /// The engine answers, then the main queue runs what the warm-up sent back.
        func answerAndDeliver(_ test: XCTestCase) {
            test.wait(for: [loadStarted], timeout: 30)
            lock.withLock { finishLoad }?()
            let bodies = lock.withLock { () -> [@Sendable () -> Void] in
                defer { delivered.removeAll() }
                return delivered
            }
            bodies.forEach { $0() }
        }
    }

    private final class Queued {
        var entries: [(synthesizer: AVSpeechSynthesizer, utterance: AVSpeechUtterance)] = []
    }

    private let passage = String(repeating: "The first iOS voice start must not freeze the app. ", count: 10)

    private func makeClient(_ engine: ColdEngine, _ queued: Queued) throws -> SystemSpeechPlaybackClient {
        let client = SystemSpeechPlaybackClient(voiceIdentifier: nil, speechRate: AVSpeechUtteranceDefaultSpeechRate)
        client.speakNarration = { queued.entries.append(($0, $1)) }
        client.engineWarmUp = engine.warmUp // after speakNarration, whose setter marks the engine warm
        _ = try client.prepareSpeechText(passage)
        return client
    }

    func testTheFirstPlayReturnsAtOnceAndSpeaksOnlyOnceTheEngineHasLoaded() throws {
        let engine = ColdEngine()
        let queued = Queued()
        let client = try makeClient(engine, queued)

        try client.play(targetId: "welcome", from: 0)

        XCTAssertTrue(queued.entries.isEmpty, "nothing goes to the synthesizer while its engine is still loading")
        XCTAssertEqual(client.playbackStartStatus(targetId: "welcome"), .pending)
        XCTAssertTrue(client.isAwaitingRenderedAudio(targetId: "welcome"), "the start watchdog waits for the load")
        XCTAssertEqual(client.diagnosticIntent, "playing")

        engine.answerAndDeliver(self)

        XCTAssertFalse(queued.entries.isEmpty, "the held passage is spoken once the engine answered")
        XCTAssertFalse(client.isAwaitingRenderedAudio(targetId: "welcome"))
        let first = try XCTUnwrap(queued.entries.first)
        client.speechSynthesizer(first.synthesizer, didStart: first.utterance)
        XCTAssertEqual(client.playbackStartStatus(targetId: "welcome"), .confirmed)
        try client.stop()
    }

    func testAPauseWhileTheEngineLoadsSpeaksNothingLater() throws {
        let engine = ColdEngine()
        let queued = Queued()
        let client = try makeClient(engine, queued)
        try client.play(targetId: "welcome", from: 0)

        try client.pause()
        engine.answerAndDeliver(self)

        XCTAssertTrue(queued.entries.isEmpty, "a paused start stays silent when the engine finishes loading")
        XCTAssertEqual(client.diagnosticIntent, "paused")
    }

    func testOnlyTheNewestStartIsSpokenWhenTheEngineLoads() throws {
        let engine = ColdEngine()
        let queued = Queued()
        let client = try makeClient(engine, queued)
        try client.play(targetId: "welcome", from: 0)
        try client.play(targetId: "welcome", from: 52)

        engine.answerAndDeliver(self)

        let synthesizers = Set(queued.entries.map { ObjectIdentifier($0.synthesizer) })
        XCTAssertEqual(synthesizers.count, 1, "the first start's utterances were dropped with its synthesizer")
        let newest = try XCTUnwrap(SpeechPlaybackPlanner.chunks(in: passage, from: 52).first)
        XCTAssertEqual(queued.entries.count, SpeechPlaybackPlanner.chunks(in: passage, from: 52).count)
        XCTAssertEqual(queued.entries.first?.utterance.speechString, newest.spokenText, "the newer start's words, from its place")
        try client.stop()
    }

    /// The PR #5740 audit: at the cap the engine may still be loading, and `speak` would then block the main thread
    /// on the rest of the load. The held start fails instead and nothing reaches the synthesizer.
    func testAnEngineStillLoadingAtTheCapFailsTheStartInsteadOfSpeaking() throws {
        let engine = ColdEngine(cap: 0.05)
        let queued = Queued()
        let client = try makeClient(engine, queued)
        try client.play(targetId: "welcome", from: 0)
        wait(for: [engine.loadStarted], timeout: 30)

        // The load never answers. Wait for the cap's answer to reach the hop back; the deadline is only a ceiling.
        let ceiling = Date().addingTimeInterval(30)
        while engine.lock.withLock({ engine.delivered.isEmpty }), Date() < ceiling {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        let bodies = engine.lock.withLock { () -> [@Sendable () -> Void] in
            defer { engine.delivered.removeAll() }
            return engine.delivered
        }
        XCTAssertEqual(bodies.count, 1)
        bodies.forEach { $0() }

        XCTAssertTrue(queued.entries.isEmpty, "nothing is spoken on the main thread while the engine is still loading")
        XCTAssertEqual(client.playbackStartStatus(targetId: "welcome"), .failed(SystemSpeechPlaybackClient.engineNotReadyFailure))
        XCTAssertFalse(client.isAwaitingRenderedAudio(targetId: "welcome"))
        XCTAssertEqual(client.diagnosticIntent, "stopped")
        try client.stop()
    }

    func testAStopWhileTheEngineLoadsSpeaksNothingLater() throws {
        let engine = ColdEngine()
        let queued = Queued()
        let client = try makeClient(engine, queued)
        try client.play(targetId: "welcome", from: 0)

        try client.stop()
        engine.answerAndDeliver(self)

        XCTAssertTrue(queued.entries.isEmpty)
        XCTAssertEqual(client.diagnosticIntent, "stopped")
    }
}
#endif
