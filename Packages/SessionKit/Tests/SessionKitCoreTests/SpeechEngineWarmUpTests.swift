import Foundation
import XCTest
@testable import SessionKit

/// The iOS voice's first `speak` after launch waited ~25 s on the main thread while the system speech engine loaded
/// (#5620). The warm-up loads it on its own queue and holds the speech until it has answered, so the caller never waits.
/// The work and the hop back are the test's, so each step is the test's to release; nothing here waits on the clock.
final class SpeechEngineWarmUpTests: XCTestCase {
    /// A load the test finishes by hand, and a `deliver` that queues bodies until the test runs them.
    private final class Rig: @unchecked Sendable {
        let lock = NSLock()
        var loads = 0
        var finishLoad: (@Sendable () -> Void)?
        var delivered: [@Sendable () -> Void] = []
        let loadStarted = XCTestExpectation(description: "the load started on the warm-up's queue")
        var loadThreadIsMain: Bool?

        func makeWarmUp(cap: TimeInterval = 3_600) -> SpeechEngineWarmUp {
            SpeechEngineWarmUp(
                cap: cap,
                queue: DispatchQueue(label: "test.warmup"),
                deliver: { [self] body in lock.withLock { delivered.append(body) } },
                work: { [self] done in
                    lock.withLock {
                        loads += 1
                        finishLoad = done
                        loadThreadIsMain = Thread.isMainThread
                    }
                    loadStarted.fulfill()
                }
            )
        }

        func runDelivered() {
            let bodies = lock.withLock { () -> [@Sendable () -> Void] in
                defer { delivered.removeAll() }
                return delivered
            }
            bodies.forEach { $0() }
        }
    }

    private final class Spoken: @unchecked Sendable {
        let lock = NSLock()
        var words: [String] = []
        func add(_ word: String) { lock.withLock { words.append(word) } }
        var all: [String] { lock.withLock { words } }
    }

    func testTheFirstSpeakWaitsForTheLoadAndNeverRunsOnTheCallersTurn() {
        let rig = Rig()
        let warmUp = rig.makeWarmUp()
        let spoken = Spoken()

        let ranNow = warmUp.whenWarm { loaded in spoken.add("first loaded=\(loaded)") }

        XCTAssertFalse(ranNow, "a cold engine must not be spoken to on the caller's thread")
        XCTAssertEqual(spoken.all, [])
        XCTAssertEqual(warmUp.currentState, .warming)
        wait(for: [rig.loadStarted], timeout: 30)
        XCTAssertEqual(rig.lock.withLock { rig.loadThreadIsMain }, false, "the load runs off the main thread")

        rig.lock.withLock { rig.finishLoad }?()
        XCTAssertTrue(warmUp.isWarm)
        XCTAssertEqual(spoken.all, [], "the held speech goes back through deliver (the main queue in the app)")
        rig.runDelivered()
        XCTAssertEqual(spoken.all, ["first loaded=true"])
    }

    func testOnceWarmTheSpeechRunsAtOnceAndTheEngineLoadsOnce() {
        let rig = Rig()
        let warmUp = rig.makeWarmUp()
        let spoken = Spoken()
        warmUp.warm()
        warmUp.warm()
        wait(for: [rig.loadStarted], timeout: 30)
        warmUp.whenWarm { _ in spoken.add("held") }
        rig.lock.withLock { rig.finishLoad }?()
        rig.lock.withLock { rig.finishLoad }?() // the engine answering twice (a second buffer) changes nothing
        rig.runDelivered()

        let ranNow = warmUp.whenWarm { _ in spoken.add("later") }

        XCTAssertTrue(ranNow)
        XCTAssertEqual(spoken.all, ["held", "later"])
        XCTAssertEqual(rig.lock.withLock { rig.loads }, 1)
    }

    /// The PR #5740 audit: a cap shorter than the load (20 s against the measured 25 s) let `speak` run on the main
    /// thread while the engine was still loading, so the freeze was shorter but not gone. At the cap the held body is
    /// told the engine is not loaded, the engine stays cold, and the load's real answer still warms it later.
    func testTheCapReportsNotLoadedAndNeverMarksTheEngineWarm() {
        let rig = Rig()
        let warmUp = rig.makeWarmUp(cap: 0.05)
        let spoken = Spoken()
        let delivered = expectation(description: "the cap answered the held body")
        let deliveredOnce = DeliverProbe(delivered)

        warmUp.whenWarm { loaded in spoken.add("loaded=\(loaded)") }
        wait(for: [rig.loadStarted], timeout: 30)
        // The load hasn't answered. Wait for the cap's answer to reach deliver; the timeout is only a ceiling.
        deliveredOnce.watch(rig)
        wait(for: [delivered], timeout: 30)
        rig.runDelivered()

        XCTAssertEqual(spoken.all, ["loaded=false"], "past the cap the caller is told not to speak")
        XCTAssertEqual(warmUp.currentState, .warming, "only the load's own answer makes the engine warm")
        XCTAssertFalse(warmUp.whenWarm { loaded in spoken.add("again loaded=\(loaded)") }, "a later start waits again")

        rig.lock.withLock { rig.finishLoad }?()
        rig.runDelivered()
        XCTAssertTrue(warmUp.isWarm)
        XCTAssertEqual(spoken.all, ["loaded=false", "again loaded=true"])
    }

    /// The engine's load holds the warm-up's queue (that is what it does to the main thread today): the cap must
    /// still fire, so it can't be queued behind the load.
    func testTheCapFiresWhileTheLoadHoldsItsQueue() {
        let release = DispatchSemaphore(value: 0)
        let warmUp = SpeechEngineWarmUp(
            cap: 0.05,
            queue: DispatchQueue(label: "test.warmup.blocked"),
            deliver: { body in body() },
            work: { done in
                release.wait()
                done()
            }
        )
        let delivered = expectation(description: "the cap answered while the load was still blocked")
        warmUp.whenWarm { loaded in
            XCTAssertFalse(loaded)
            delivered.fulfill()
        }

        wait(for: [delivered], timeout: 30)
        XCTAssertFalse(warmUp.isWarm)
        release.signal()
    }

    func testAlreadyWarmRunsEverythingAtOnce() {
        let warmUp = SpeechEngineWarmUp.alreadyWarm()
        let spoken = Spoken()
        XCTAssertTrue(warmUp.whenWarm { loaded in spoken.add("now loaded=\(loaded)") })
        XCTAssertEqual(spoken.all, ["now loaded=true"])
    }

    /// Fulfils `expectation` once the rig's deliver has received a body, checked from a background poll.
    private final class DeliverProbe: @unchecked Sendable {
        let expectation: XCTestExpectation
        init(_ expectation: XCTestExpectation) { self.expectation = expectation }
        func watch(_ rig: Rig) {
            DispatchQueue.global().async { [self] in
                let ceiling = Date().addingTimeInterval(30)
                while rig.lock.withLock({ rig.delivered.isEmpty }), Date() < ceiling { usleep(1_000) }
                expectation.fulfill()
            }
        }
    }
}
