import Foundation
import XCTest
@testable import SessionKit

/// #6388: the true/false answers a listener's Shortcut branches on. "Playing" must be false for an item the listener
/// paused, or a Shortcut meant for listening runs while they have stopped.
final class ShortcutStatusQueryTests: XCTestCase {
    private typealias Reading = ShortcutStatusQuery.PlayingReading

    func testPlayingOnlyWhileAnItemPlays() {
        let rows: [(PlaybackStatus, Bool, PlaybackTransportState?, Bool, String)] = [
            (.playing, true, .playing, true, "playing"),
            (.starting, true, .playing, true, "sound has begun, the status has not caught up"),
            (.playing, true, nil, true, "playing, from a player that can't say"),
            (.playing, true, .waiting, false, "status says playing, the player is waiting"),
            (.playing, true, .paused, false, "status says playing, the player is paused"),
            (.playing, true, .stopped, false, "status says playing, the player has stopped"),
            (.playing, true, .failed, false, "status says playing, the player failed"),
            (.starting, true, .waiting, false, "a start that makes no sound"),
            (.starting, true, .stopped, false, "a start with no player"),
            (.starting, true, nil, false, "a start nobody can confirm"),
            (.paused, true, .playing, false, "paused, by the listener or by the system"),
            (.recording, true, .playing, false, "a Margin recording over it"),
            (.failed, true, .playing, false, "failed"),
            (.idle, true, .playing, false, "finished or never started"),
            (.playing, false, .playing, false, "nothing open in the player"),
        ]
        for (status, hasSession, transport, expected, name) in rows {
            XCTAssertEqual(ShortcutStatusQuery.isPlaying(
                Reading(status: status, hasSession: hasSession, transport: transport)), expected, name)
        }
    }

    /// The owner's report of 2026-12-22: yes, with nothing playing.
    func testAStatusLeftOnPlayingOverASilentPlayerIsNo() async {
        for transport in [PlaybackTransportState.waiting, .paused, .stopped, .failed] {
            let (answer, looks) = await ask([Reading(status: .playing, hasSession: true, transport: transport)])
            XCTAssertFalse(answer, transport.rawValue)
            XCTAssertEqual(looks, ShortcutStatusQuery.playingReadings, transport.rawValue)
        }
    }

    func testAGapBetweenSentencesIsStillPlaying() async {
        let gap = Reading(status: .playing, hasSession: true, transport: .waiting)
        let sound = Reading(status: .playing, hasSession: true, transport: .playing)
        let (answer, looks) = await ask([gap, gap, sound, sound])
        XCTAssertTrue(answer)
        XCTAssertEqual(looks, 4)
        let steady = await ask([sound])
        XCTAssertTrue(steady.answer)
        XCTAssertEqual(steady.looks, 2)
    }

    /// iOS wakes the app for the Shortcut before it hears that another app stopped its audio.
    func testAnInterruptionHeardAfterTheFirstLookIsNo() async {
        let (answer, looks) = await ask([
            Reading(status: .playing, hasSession: true, transport: .playing),
            Reading(status: .paused, hasSession: true, transport: .paused),
        ])
        XCTAssertFalse(answer)
        XCTAssertEqual(looks, 2)
    }

    func testAPausedOrEmptyPlayerIsNoAtOnce() async {
        for reading in [
            Reading(status: .paused, hasSession: true, transport: .paused),
            Reading(status: .playing, hasSession: false, transport: nil),
        ] {
            let (answer, looks) = await ask([reading])
            XCTAssertFalse(answer)
            XCTAssertEqual(looks, 1)
        }
    }

    /// Plays the readings in order, repeating the last, with no real waiting.
    private func ask(_ readings: [Reading]) async -> (answer: Bool, looks: Int) {
        var looks = 0
        let answer = await ShortcutStatusQuery.isPlaying(
            read: {
                defer { looks += 1 }
                return readings[min(looks, readings.count - 1)]
            },
            wait: {}
        )
        return (answer, looks)
    }

    func testLiveSessionRunningOnlyForARunningNamedSession() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertFalse(ShortcutStatusQuery.isLiveSessionRunning(nil), "no session")
        XCTAssertTrue(ShortcutStatusQuery.isLiveSessionRunning(LiveSession(id: "a", kind: .other, startedAt: start)))
        XCTAssertFalse(ShortcutStatusQuery.isLiveSessionRunning(
            LiveSession(id: "b", kind: .other, startedAt: start, endedAt: start.addingTimeInterval(60))), "ended")
        XCTAssertFalse(ShortcutStatusQuery.isLiveSessionRunning(
            LiveSession(id: "c", kind: .other, startedAt: start, isQuick: true)), "a quick session is not a live session")
        XCTAssertFalse(ShortcutStatusQuery.isLiveSessionRunning(
            LiveSession(id: "d", kind: .paper, startedAt: start, savedItemId: "item")), "saved to the Library")
    }

    /// The action and Add Margin must agree: whenever the worker names a running session, the answer is yes.
    func testAgreesWithTheSessionAddMarginFilesInto() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "shortcut-status-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let worker = LiveSessionFileWorker(clock: { .distantPast }, root: root)
        let before = await worker.runningSession()
        XCTAssertFalse(ShortcutStatusQuery.isLiveSessionRunning(before))
        try await worker.save(LiveSession(id: "running", kind: .other, title: "Talk", startedAt: start), generation: 1)
        let after = await worker.runningSession()
        XCTAssertEqual(after?.id, "running")
        XCTAssertTrue(ShortcutStatusQuery.isLiveSessionRunning(after))
    }
}
