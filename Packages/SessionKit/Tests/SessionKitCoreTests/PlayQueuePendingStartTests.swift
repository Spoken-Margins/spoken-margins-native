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
        XCTAssertFalse(pending.startEnded("episode", outcome: .refused, in: &queue))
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
        XCTAssertFalse(pending.startEnded("episode", outcome: .started, in: &queue), "already settled by the snapshot")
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
        XCTAssertTrue(pending.startEnded("episode", outcome: .started, in: &queue))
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
        XCTAssertFalse(pending.startEnded("other", outcome: .started, in: &queue))
        XCTAssertEqual(pending.itemId, "episode")
        XCTAssertEqual(queue.itemIds, ["episode"])
    }

    // MARK: - The advance as a pass over the queue

    /// Review of #6390: an episode that can't play offline, kept first, blocked every item behind it at every finish.
    /// It keeps its place and the next item that can start plays.
    func testAnItemThatCantStartKeepsItsPlaceAndTheNextOnePlays() {
        var queue = PlayQueue(itemIds: ["offline-1", "offline-2", "article", "after"])
        var pending = PlayQueuePendingStart()
        var tried: [String] = []
        let result = advance(&queue, &pending, refusing: ["offline-1", "offline-2"]) { tried.append($0) }
        XCTAssertEqual(result?.itemId, "article")
        XCTAssertEqual(result?.attempt, .started)
        XCTAssertEqual(tried, ["offline-1", "offline-2", "article"], "each item is tried once, in order")
        XCTAssertEqual(queue.itemIds, ["offline-1", "offline-2", "after"], "the refused ones keep their places")
        XCTAssertNil(pending.itemId)
    }

    /// Every item refused: one pass, no loop, and the queue is as it was.
    func testWhenNothingCanStartThePassEndsAfterOneTryEachAndLosesNothing() {
        var queue = PlayQueue(itemIds: ["a", "b", "c"])
        var pending = PlayQueuePendingStart()
        var tried: [String] = []
        let result = advance(&queue, &pending, refusing: ["a", "b", "c"]) { tried.append($0) }
        XCTAssertEqual(result?.attempt, .refused)
        XCTAssertEqual(tried, ["a", "b", "c"])
        XCTAssertEqual(queue.itemIds, ["a", "b", "c"])
    }

    /// A refusal that holds for every item (a Margin being recorded) stops at the first try.
    func testARefusalForEveryItemStopsThePassAtTheFirstTry() {
        var queue = PlayQueue(itemIds: ["a", "b"])
        var tried: [String] = []
        let result = PlayQueueAdvanceRun.run(choose: { refused in
            queue.itemIds.first { !refused.contains($0) }
        }, tryStart: { tried.append($0); return .refusedAll })
        XCTAssertEqual(result?.attempt, .refusedAll)
        XCTAssertEqual(tried, ["a"])
    }

    /// A `choose` that hands back an item already refused can't make the pass loop.
    func testThePassNeverTriesAnItemTwice() {
        var tries = 0
        let result = PlayQueueAdvanceRun.run(choose: { _ in "same" }, tryStart: { _ in tries += 1; return .refused })
        XCTAssertEqual(tries, 1)
        XCTAssertEqual(result?.itemId, "same")
    }

    /// Review of #6390: a Spoken Note's routed start that lands after the advance's ceiling played and stayed first,
    /// so it played again at the next finish. A start seen late still takes it out of the queue.
    func testARoutedStartThatLandsAfterTheCeilingStillLeavesTheQueue() {
        var queue = PlayQueue(itemIds: ["note", "after"])
        var pending = PlayQueuePendingStart()
        _ = pending.beginAdvance(in: &queue, isAvailable: all, replacing: "finished-session")
        XCTAssertFalse(pending.startEnded("note", outcome: .awaitingRoutedStart, in: &queue))
        XCTAssertEqual(queue.itemIds, ["note", "after"], "not started yet: it keeps its place")
        XCTAssertTrue(pending.snapshotChanged(&queue, itemId: "note", sessionId: "late-session"))
        XCTAssertEqual(queue.itemIds, ["after"])
        XCTAssertNil(pending.itemId)
    }

    /// The app quits after the advance chose its item and before the start ran: the queue file, written as the
    /// advance chose (as the app's `PlayQueueController.update` does), still holds the item, in the format the last
    /// shipped build reads. Drives the real pass; under the old pop-first order the file had lost the item here.
    func testAQuitBetweenTheAdvanceAndItsStartLeavesTheFileWithTheItem() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "pending-start-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PlayQueueStore(fileURL: directory.appending(path: "play-queue.json"))
        var queue = PlayQueue(itemIds: ["episode", "after"])
        try store.save(queue)
        var pending = PlayQueuePendingStart()
        var onDiskAtStart: [String]?
        _ = PlayQueueAdvanceRun.run(choose: { refused in
            let next = pending.beginAdvance(in: &queue, isAvailable: all, skipping: refused, replacing: nil)
            try? store.save(queue)
            return next
        }, tryStart: { _ in
            onDiskAtStart = store.load().itemIds // the app is killed here
            return .refusedAll
        })
        XCTAssertEqual(onDiskAtStart, ["episode", "after"])
    }

    /// The app's advance in miniature: choose through `beginAdvance(skipping:)`, then a start that is refused for
    /// `refusing` and otherwise reaches a new session.
    private func advance(
        _ queue: inout PlayQueue, _ pending: inout PlayQueuePendingStart, refusing: Set<String>, onTry: (String) -> Void
    ) -> (itemId: String, attempt: PlayQueueAdvanceRun.Attempt)? {
        PlayQueueAdvanceRun.run(choose: { refused in
            pending.beginAdvance(in: &queue, isAvailable: all, skipping: refused, replacing: "finished-session")
        }, tryStart: { id in
            onTry(id)
            if refusing.contains(id) {
                _ = pending.startEnded(id, outcome: .refused, in: &queue)
                return .refused
            }
            _ = pending.snapshotChanged(&queue, itemId: id, sessionId: "session-\(id)")
            return .started
        })
    }
}
