import XCTest
@testable import SessionKit

final class NowPinnedSlotTests: XCTestCase {
    func testSpeechAskTakesTheSlotOnlyWhenNothingElseHoldsIt() {
        for friend in [false, true] {
            for footnote in [false, true] {
                for locked in [false, true] {
                    for doneLine in [false, true] {
                        let slot = NowPinnedSlot(friendsMarginCardShowing: friend, footnoteCardShowing: footnote,
                                                 recordingIsLocked: locked, guidedStartEnding: doneLine)
                        XCTAssertEqual(slot.isFreeForSpeechAsk, !friend && !footnote && !locked && !doneLine,
                                       "friend \(friend), footnote \(footnote), locked \(locked), guide ending \(doneLine)")
                    }
                }
            }
        }
    }

    /// #5966: "Guided start done" and the Speech Recognition ask came up together after hear it land. The ask waits while
    /// the guide is ending (its first Margin saved, then the done line); the slot is free again the moment it has ended.
    func testSpeechAskWaitsForTheGuidedStartDoneLine() {
        var slot = NowPinnedSlot(friendsMarginCardShowing: false, footnoteCardShowing: false, recordingIsLocked: false,
                                 guidedStartEnding: true)
        XCTAssertFalse(slot.isFreeForSpeechAsk)
        slot.guidedStartEnding = false
        XCTAssertTrue(slot.isFreeForSpeechAsk)
    }
}
