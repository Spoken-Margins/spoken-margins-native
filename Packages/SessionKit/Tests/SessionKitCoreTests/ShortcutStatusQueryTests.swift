import Foundation
import XCTest
@testable import SessionKit

/// #6388: the true/false answers a listener's Shortcut branches on. "Playing" must be false for an item the listener
/// paused, or a Shortcut meant for listening runs while they have stopped.
final class ShortcutStatusQueryTests: XCTestCase {
    func testPlayingOnlyWhileAnItemPlays() {
        let rows: [(PlaybackStatus, Bool, Bool, String)] = [
            (.playing, true, true, "playing"),
            (.starting, true, true, "starting"),
            (.paused, true, false, "paused, by the listener or by the system"),
            (.recording, true, false, "a Margin recording over it"),
            (.failed, true, false, "failed"),
            (.idle, true, false, "finished or never started"),
            (.playing, false, false, "nothing open in the player"),
            (.starting, false, false, "nothing open, starting"),
        ]
        for (status, hasSession, expected, name) in rows {
            XCTAssertEqual(ShortcutStatusQuery.isPlaying(status: status, hasSession: hasSession), expected, name)
        }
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
