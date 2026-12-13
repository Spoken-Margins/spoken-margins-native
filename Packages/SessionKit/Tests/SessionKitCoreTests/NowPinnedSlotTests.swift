import XCTest
@testable import SessionKit

final class NowPinnedSlotTests: XCTestCase {
    func testSpeechAskTakesTheSlotOnlyWhenNothingElseHoldsIt() {
        for friend in [false, true] {
            for footnote in [false, true] {
                for locked in [false, true] {
                    for doneLine in [false, true] {
                        let slot = NowPinnedSlot(friendsMarginCardShowing: friend, footnoteCardShowing: footnote,
                                                 recordingIsLocked: locked, guideDoneLineShowing: doneLine)
                        XCTAssertEqual(slot.isFreeForSpeechAsk, !friend && !footnote && !locked && !doneLine,
                                       "friend \(friend), footnote \(footnote), locked \(locked), done line \(doneLine)")
                    }
                }
            }
        }
    }

    /// #5966: "Guided start done" and the Speech Recognition ask came up together after hear it land. The ask waits for
    /// the done line to go; the slot is free again the moment it has.
    func testSpeechAskWaitsForTheGuidedStartDoneLine() {
        var slot = NowPinnedSlot(friendsMarginCardShowing: false, footnoteCardShowing: false, recordingIsLocked: false,
                                 guideDoneLineShowing: true)
        XCTAssertFalse(slot.isFreeForSpeechAsk)
        slot.guideDoneLineShowing = false
        XCTAssertTrue(slot.isFreeForSpeechAsk)
    }
}
