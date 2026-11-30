import Foundation
import SessionKit
import XCTest

/// #5357: the owner's long Substack post on its third section showed Skim either side of the title and nothing that
/// reached the queue. The chapter row offers the queue only on the last stretch; the dock's Next is offered whatever
/// the chapter row shows.
final class QueueSkipControlTests: XCTestCase {
    /// Chapter 1 of 10 with a chapter ahead and a queued item: the chapter row's forward slot is Skim (or Next chapter),
    /// so it can't offer the queue there, and the dock's Next is enabled.
    func testAMultiChapterItemOnItsFirstChapterOffersTheQueueInTheDock() {
        let chapterRow = NextChapterSummaryRule.forwardControl(
            isAvailable: true, skimRowShown: true, canSkimForward: true, hasQueuedNext: true)
        XCTAssertEqual(chapterRow, .skim, "the chapter row keeps Skim on chapter 1, so it can't reach the queue")
        let standIn = NextChapterSummaryRule.forwardControl(
            isAvailable: true, skimRowShown: true, canSkimForward: false, hasQueuedNext: true)
        XCTAssertEqual(standIn, .nextChapterInSkimSlot, "nor with Next chapter standing in for Skim")
        XCTAssertEqual(QueueSkipControl.state(hasQueuedNext: true, navigationLocked: false), .enabled)
    }

    /// An item with no Skim row: the chapter row's forward slot is hidden and never offers the queue; the dock does.
    func testAnItemWithNoSkimRowOffersTheQueueInTheDock() {
        let chapterRow = NextChapterSummaryRule.forwardControl(
            isAvailable: false, skimRowShown: false, canSkimForward: false, hasQueuedNext: true)
        XCTAssertEqual(chapterRow, .hidden)
        XCTAssertEqual(QueueSkipControl.state(hasQueuedNext: true, navigationLocked: false), .enabled)
    }

    func testNothingQueuedHidesIt() {
        XCTAssertEqual(QueueSkipControl.state(hasQueuedNext: false, navigationLocked: false), .hidden)
        XCTAssertEqual(QueueSkipControl.state(hasQueuedNext: false, navigationLocked: true), .hidden)
    }

    func testARecordingOrImportedCommentaryDimsIt() {
        XCTAssertEqual(QueueSkipControl.state(hasQueuedNext: true, navigationLocked: true), .disabled)
    }
}
