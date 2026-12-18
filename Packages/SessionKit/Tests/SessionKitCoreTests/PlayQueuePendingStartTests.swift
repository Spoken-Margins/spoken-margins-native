import Foundation
import XCTest
@testable import SessionKit

/// The queue's own advance keeps a queued item in the queue until its start reaches a session. Before this, the advance
/// took the item off the queue and wrote the file before starting it, so a refused start (an episode streamed only
/// while offline, a Margin being recorded) or the app quitting in between lost the item for good.
final class PlayQueuePendingStartTests: XCTestCase {
    private let all: (String) -> Bool = { _ in true }

    func testARefusedAdvanceKeepsTheItemInItsPlace() {
        var queue = PlayQueue(itemIds: ["episode", "after"])
        var pending = PlayQueuePendingStart()
        let next = pending.beginAdvance(in: &queue, isAvailable: all, replacing: "finished-session")
        XCTAssertEqual(next, "episode")
        XCTAssertEqual(queue.itemIds, ["episode", "after"], "nothing leaves the queue before the start has run")

        // The start was refused: the snapshot never shows the episode, and the advance ends without a start.
        XCTAssertFalse(pending.snapshotChanged(&queue, itemId: "playing-before", sessionId: "finished-session"))
        XCTAssertFalse(pending.startEnded("episode", started: false, in: &queue))
        XCTAssertEqual(queue.itemIds, ["episode", "after"], "a refused start keeps its place")
        XCTAssertNil(pending.itemId)
    }

    func testTheItemLeavesTheQueueWhenItsOwnSessionIsSeen() {
        var queue = PlayQueue(itemIds: ["episode", "after"])
        var pending = PlayQueuePendingStart()
        _ = pending.beginAdvance(in: &queue, isAvailable: all, replacing: "finished-session")
        XCTAssertTrue(pending.snapshotChanged(&queue, itemId: "episode", sessionId: "new-session"))
        XCTAssertEqual(queue.itemIds, ["after"])
        XCTAssertNil(pending.itemId)
        XCTAssertFalse(pending.startEnded("episode", started: true, in: &queue), "already settled by the snapshot")
        XCTAssertEqual(queue.itemIds, ["after"])
    }

    /// The same item queued while it was playing: a snapshot of the session that just finished is not its new start.
    func testTheFinishedSessionOfTheSameItemIsNotItsStart() {
        var queue = PlayQueue(itemIds: ["a", "b"])
        var pending = PlayQueuePendingStart()
        _ = pending.beginAdvance(in: &queue, isAvailable: all, replacing: "a-old")
        XCTAssertFalse(pending.snapshotChanged(&queue, itemId: "a", sessionId: "a-old"))
        XCTAssertFalse(pending.snapshotChanged(&queue, itemId: "a", sessionId: nil))
        XCTAssertEqual(queue.itemIds, ["a", "b"])
    }

    /// A start that ran but whose snapshot change was not seen (a resume of the item's own session) still leaves.
    func testAStartedAdvanceLeavesTheQueueEvenWithoutASessionSnapshot() {
        var queue = PlayQueue(itemIds: ["episode", "after"])
        var pending = PlayQueuePendingStart()
        _ = pending.beginAdvance(in: &queue, isAvailable: all, replacing: nil)
        XCTAssertTrue(pending.startEnded("episode", started: true, in: &queue))
        XCTAssertEqual(queue.itemIds, ["after"])
    }

    /// Deleted items ahead of the next are dropped on the way, as `popNext` did, so one never jams the queue.
    func testDeletedItemsAheadAreDroppedAndTheNextStays() {
        var queue = PlayQueue(itemIds: ["gone", "episode", "after"])
        var pending = PlayQueuePendingStart()
        let next = pending.beginAdvance(in: &queue, isAvailable: { $0 != "gone" }, replacing: nil)
        XCTAssertEqual(next, "episode")
        XCTAssertEqual(queue.itemIds, ["episode", "after"])

        var empty = PlayQueue(itemIds: ["gone"])
        XCTAssertNil(pending.beginAdvance(in: &empty, isAvailable: { $0 != "gone" }, replacing: nil))
        XCTAssertTrue(empty.isEmpty)
    }

    /// An end for another item (a stale advance) changes nothing for the one in flight.
    func testAnEndForAnotherItemLeavesThePendingStartAlone() {
        var queue = PlayQueue(itemIds: ["episode"])
        var pending = PlayQueuePendingStart()
        _ = pending.beginAdvance(in: &queue, isAvailable: all, replacing: nil)
        XCTAssertFalse(pending.startEnded("other", started: true, in: &queue))
        XCTAssertEqual(pending.itemId, "episode")
        XCTAssertEqual(queue.itemIds, ["episode"])
    }

    /// The app is killed after the advance began and before the start ran: the queue file still holds the item, in the
    /// format the last shipped build reads.
    func testAQuitBetweenTheAdvanceAndItsStartLeavesTheFileWithTheItem() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "pending-start-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlayQueueStore(fileURL: directory.appending(path: "play-queue.json"))
        var queue = PlayQueue(itemIds: ["episode", "after"])
        try store.save(queue)
        var pending = PlayQueuePendingStart()
        _ = pending.beginAdvance(in: &queue, isAvailable: all, replacing: nil)
        try store.save(queue) // what the app writes as the advance begins
        XCTAssertEqual(store.load().itemIds, ["episode", "after"])
    }
}
