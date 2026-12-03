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

        let ranNow = warmUp.whenWarm { spoken.add("first") }

        XCTAssertFalse(ranNow, "a cold engine must not be spoken to on the caller's thread")
        XCTAssertEqual(spoken.all, [])
        XCTAssertEqual(warmUp.currentState, .warming)
        wait(for: [rig.loadStarted], timeout: 30)
        XCTAssertEqual(rig.lock.withLock { rig.loadThreadIsMain }, false, "the load runs off the main thread")

        rig.lock.withLock { rig.finishLoad }?()
        XCTAssertTrue(warmUp.isWarm)
        XCTAssertEqual(spoken.all, [], "the held speech goes back through deliver (the main queue in the app)")
        rig.runDelivered()
        XCTAssertEqual(spoken.all, ["first"])
    }

    func testOnceWarmTheSpeechRunsAtOnceAndTheEngineLoadsOnce() {
        let rig = Rig()
        let warmUp = rig.makeWarmUp()
        let spoken = Spoken()
        warmUp.warm()
        warmUp.warm()
        wait(for: [rig.loadStarted], timeout: 30)
        warmUp.whenWarm { spoken.add("held") }
        rig.lock.withLock { rig.finishLoad }?()
        rig.lock.withLock { rig.finishLoad }?() // the engine answering twice (a second buffer) changes nothing
        rig.runDelivered()

        let ranNow = warmUp.whenWarm { spoken.add("later") }

        XCTAssertTrue(ranNow)
        XCTAssertEqual(spoken.all, ["held", "later"])
        XCTAssertEqual(rig.lock.withLock { rig.loads }, 1)
    }

    /// An engine that never answers must not hold playback forever: at the cap the held speech is let through.
    func testAStalledLoadLetsTheSpeechThroughAtTheCap() {
        let rig = Rig()
        let warmUp = rig.makeWarmUp(cap: 0.05)
        let spoken = Spoken()
        let delivered = expectation(description: "the cap released the held speech")

        warmUp.whenWarm {
            spoken.add("after the cap")
            delivered.fulfill()
        }
        wait(for: [rig.loadStarted], timeout: 30)
        // The load never calls done. Poll for the cap's release; the timeout is only a ceiling.
        let deadline = Date().addingTimeInterval(30)
        while !warmUp.isWarm, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        rig.runDelivered()

        wait(for: [delivered], timeout: 30)
        XCTAssertEqual(spoken.all, ["after the cap"])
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
        let delivered = expectation(description: "the cap released the held speech while the load was still blocked")
        warmUp.whenWarm { delivered.fulfill() }

        wait(for: [delivered], timeout: 30)
        XCTAssertTrue(warmUp.isWarm)
        release.signal()
    }

    func testAlreadyWarmRunsEverythingAtOnce() {
        let warmUp = SpeechEngineWarmUp.alreadyWarm()
        let spoken = Spoken()
        XCTAssertTrue(warmUp.whenWarm { spoken.add("now") })
        XCTAssertEqual(spoken.all, ["now"])
    }
}
