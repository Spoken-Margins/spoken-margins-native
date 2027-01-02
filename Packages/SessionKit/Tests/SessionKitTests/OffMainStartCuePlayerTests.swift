import Foundation
import XCTest
@testable import SessionKitAudio
#if canImport(AVFoundation)
import AVFoundation

/// #5741: the start chime and waiting sound are made off the main thread, and a start that resolves meanwhile must
/// still never get its chime over the first words.
@MainActor
final class OffMainStartCuePlayerTests: XCTestCase {
    /// An audio system that answers when the test says so.
    private final class HeldGate: @unchecked Sendable {
        let asked = XCTestExpectation(description: "the audio system was asked")
        private let answer = DispatchSemaphore(value: 0)
        init() { asked.assertForOverFulfill = false } // asked again by a second sound
        func ask() -> String? {
            asked.fulfill()
            answer.wait()
            return nil
        }
        func open() { answer.signal() }
    }

    func testAStopWhileTheChimeIsBeingMadeDropsItAndTheNextStartStillGetsOne() async {
        let gate = HeldGate()
        let player = OffMainStartCuePlayer(sessionGate: { gate.ask() })
        let first = Task { await player.playChime() }
        await fulfillment(of: [gate.asked], timeout: 30) // the main thread waits here only for the ask, not the answer
        player.stop()
        gate.open()
        let outcome = await first.value
        XCTAssertEqual(outcome, OffMainStartCuePlayer.dropped)
        XCTAssertNil(player.chimePlayer)
        XCTAssertEqual(player.startsAsked, 0, "it was never told to play, so nothing could reach the first words")

        gate.open()
        let second = await player.playChime()
        XCTAssertNotEqual(second, OffMainStartCuePlayer.dropped, "an old stop does not silence a later start")
        player.stop()
    }

    func testAFadeWhileTheWaitingSoundIsBeingMadeDropsItAndSaysNothingWasSounding() async {
        let gate = HeldGate()
        let player = OffMainStartCuePlayer(sessionGate: { gate.ask() })
        let scheduled = Task { await player.scheduleWaitingSound(after: 60) }
        await fulfillment(of: [gate.asked], timeout: 30)
        XCTAssertFalse(player.fadeOut(over: 0.02))
        gate.open()
        let outcome = await scheduled.value
        XCTAssertEqual(outcome, OffMainStartCuePlayer.dropped)
        XCTAssertNil(player.waitingPlayer)
    }

    func testARefusedSessionStaysSilentAndSaysWhy() async {
        let player = OffMainStartCuePlayer(sessionGate: { "skipped:session_not_playback" })
        let chime = await player.playChime()
        let waiting = await player.scheduleWaitingSound(after: 2)
        XCTAssertEqual(chime, "skipped:session_not_playback")
        XCTAssertEqual(waiting, "skipped:session_not_playback")
        XCTAssertNil(player.chimePlayer)
    }
}
#endif
