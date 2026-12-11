import XCTest
@testable import SessionKit

final class LibraryPresentationTests: XCTestCase {
    /// #6129, Build 39, 2026-12-10: deleting the item the Continue row stood for removed its row and, in the same update,
    /// moved the next in-progress item to the top. UIKit's list aborted on that update. Deleting it must only delete.
    func testDeletingTheContinueItemRemovesItsRowAndMovesNoOther() {
        let paused = libraryRow(id: "paused", title: "Just added", progress: 5, lastListenedAt: Date(timeIntervalSince1970: 300))
        let older = libraryRow(id: "older", title: "Older", progress: 40, lastListenedAt: Date(timeIntervalSince1970: 100))
        let plain = libraryRow(id: "plain", title: "Plain", progress: 0, lastListenedAt: nil)
        let before = [plain, older, paused]
        func ids(_ rows: [LibraryItemRow], current: String?) -> [String] {
            LibraryCollectionListEngine.listing(rows: rows, collections: [], query: LibraryQuery(), mode: .allItems, currentItemID: current).map(\.id)
        }
        var slot = LibraryContinueSlot()
        slot.appeared(candidate: LibraryPresentation.continueItem(in: before, activeItemId: "paused")?.id)
        XCTAssertEqual(slot.shownID, "paused")
        let shownBefore = ids(before, current: slot.shownID)
        XCTAssertEqual(shownBefore.first, "paused")

        let after = [plain, older]
        let rule = LibraryPresentation.continueItem(in: after, activeItemId: nil)?.id
        XCTAssertEqual(rule, "older", "the rule alone would promote the next in-progress item")
        slot.update(candidate: rule, activeItemID: nil, rowIDs: Set(after.map(\.id)))
        XCTAssertNil(slot.shownID)
        XCTAssertEqual(ids(after, current: slot.shownID), shownBefore.filter { $0 != "paused" },
                       "only the deleted row goes; without the slot \"older\" jumps to the top in the same update")

        slot.update(candidate: "older", activeItemID: nil, rowIDs: Set(after.map(\.id)))
        XCTAssertNil(slot.shownID, "a later refresh doesn't promote it either while the Library stays on screen")
        slot.update(candidate: "plain", activeItemID: "plain", rowIDs: Set(after.map(\.id)))
        XCTAssertEqual(slot.shownID, "plain", "an item the listener starts takes the slot")
        slot.appeared(candidate: "older")
        XCTAssertEqual(slot.shownID, "older", "the next appearance picks by the rule again")
    }

    func testTheSlotFollowsTheRuleWhenNothingLeaves() {
        var slot = LibraryContinueSlot()
        slot.appeared(candidate: "a")
        slot.update(candidate: "b", activeItemID: "b", rowIDs: ["a", "b"])
        XCTAssertEqual(slot.shownID, "b")
        slot.update(candidate: nil, activeItemID: nil, rowIDs: ["a", "b"])
        XCTAssertNil(slot.shownID)
        slot.update(candidate: "a", activeItemID: nil, rowIDs: ["a", "b"])
        XCTAssertEqual(slot.shownID, "a", "no row left, so the rule's pick shows as before")
    }

    func testContinueItemPrefersTheActiveUnfinishedItem() throws {
        let active = libraryRow(
            id: "active",
            title: "Active",
            progress: 0,
            lastListenedAt: Date(timeIntervalSince1970: 10)
        )
        let newer = libraryRow(
            id: "newer",
            title: "Newer",
            progress: 45,
            lastListenedAt: Date(timeIntervalSince1970: 100)
        )

        let selected = try XCTUnwrap(
            LibraryPresentation.continueItem(in: [newer, active], activeItemId: active.id)
        )

        XCTAssertEqual(selected.id, active.id)
    }

    func testContinueItemFallsBackToMostRecentlyListenedUnfinishedItem() throws {
        let older = libraryRow(
            id: "older",
            title: "Older",
            progress: 20,
            lastListenedAt: Date(timeIntervalSince1970: 10)
        )
        let newer = libraryRow(
            id: "newer",
            title: "Newer",
            progress: 30,
            lastListenedAt: Date(timeIntervalSince1970: 20)
        )
        let completed = libraryRow(
            id: "completed",
            title: "Completed",
            progress: 100,
            lastListenedAt: Date(timeIntervalSince1970: 30)
        )
        let unplayed = libraryRow(
            id: "unplayed",
            title: "Unplayed",
            progress: 0,
            lastListenedAt: Date(timeIntervalSince1970: 40)
        )

        let selected = try XCTUnwrap(
            LibraryPresentation.continueItem(
                in: [older, completed, unplayed, newer],
                activeItemId: "missing"
            )
        )

        XCTAssertEqual(selected.id, newer.id)
    }

    func testContinueItemUsesIdentifierAsStableTieBreaker() throws {
        let sameDate = Date(timeIntervalSince1970: 100)
        let zulu = libraryRow(id: "zulu", title: "Zulu", progress: 10, lastListenedAt: sameDate)
        let alpha = libraryRow(id: "alpha", title: "Alpha", progress: 10, lastListenedAt: sameDate)

        let selected = try XCTUnwrap(
            LibraryPresentation.continueItem(in: [zulu, alpha], activeItemId: nil)
        )

        XCTAssertEqual(selected.id, alpha.id)
    }

    func testContinueItemDoesNotSuggestNinetyNinePercentItems() throws {
        let activeNearComplete = libraryRow(
            id: "active-near-complete",
            title: "Near complete",
            progress: 99,
            lastListenedAt: Date(timeIntervalSince1970: 30)
        )
        let eligible = libraryRow(
            id: "eligible",
            title: "Eligible",
            progress: 98,
            lastListenedAt: Date(timeIntervalSince1970: 20)
        )

        let selected = try XCTUnwrap(
            LibraryPresentation.continueItem(
                in: [activeNearComplete, eligible],
                activeItemId: activeNearComplete.id
            )
        )

        XCTAssertEqual(selected.id, eligible.id)
        XCTAssertNil(
            LibraryPresentation.continueItem(
                in: [activeNearComplete],
                activeItemId: activeNearComplete.id
            )
        )
    }

    func testMarkedCompleteItemIsExcludedEvenWhenActiveSessionStillHasProgress() {
        let completed = LibraryItemRow(id: "done", title: "Done", status: "Ready", canDelete: true, hasContinuationSession: true, continuationProgressPercent: 35, isCompleted: true)
        XCTAssertNil(LibraryPresentation.continueItem(in: [completed], activeItemId: completed.id))
    }

    func testContinueItemIsNilWithoutAnEligibleUnfinishedItem() {
        let completed = libraryRow(id: "completed", title: "Completed", progress: 100)
        let unplayed = libraryRow(id: "unplayed", title: "Unplayed", progress: 0)
        let noSession = libraryRow(id: "none", title: "No Session", progress: nil)

        XCTAssertNil(
            LibraryPresentation.continueItem(
                in: [completed, unplayed, noSession],
                activeItemId: completed.id
            )
        )
        XCTAssertNil(LibraryPresentation.continueItem(in: [], activeItemId: nil))
    }

    private func libraryRow(
        id: String,
        title: String,
        progress: Int?,
        lastListenedAt: Date? = nil
    ) -> LibraryItemRow {
        LibraryItemRow(
            id: id,
            title: title,
            status: "Ready",
            canDelete: true,
            hasContinuationSession: progress != nil,
            continuationProgressPercent: progress,
            lastListenedAt: lastListenedAt
        )
    }
}
