import XCTest
@testable import SessionKit

/// #5957: the player's times go under the bar only when beside it they would leave the bar too narrow.
final class PlaybackScrubberFitTests: XCTestCase {
    /// An iPhone SE upright: 375 pt less the dock's 22 pt sides.
    private let seRow = 331.0

    func testStandardSizesKeepTheTimesBesideTheBar() {
        // About "3:48:01" and "−3:48:01" at the largest standard size.
        XCTAssertFalse(PlaybackScrubberFit.labelsGoUnderBar(rowWidth: seRow, leadingWidth: 66, trailingWidth: 75))
    }

    func testTimesThatWouldStarveTheBarGoUnderIt() {
        // About "5:21" and "−5:21" at accessibility5, where the time left broke as "−5:1" over "9".
        XCTAssertTrue(PlaybackScrubberFit.labelsGoUnderBar(rowWidth: seRow, leadingWidth: 96, trailingWidth: 120))
    }

    func testTheBoundaryIsTheMinimumBarWidth() {
        let labels = seRow - 2 * PlaybackScrubberFit.spacing - PlaybackScrubberFit.minimumBarWidth
        XCTAssertFalse(PlaybackScrubberFit.labelsGoUnderBar(rowWidth: seRow, leadingWidth: labels / 2, trailingWidth: labels / 2))
        XCTAssertTrue(PlaybackScrubberFit.labelsGoUnderBar(rowWidth: seRow, leadingWidth: labels / 2 + 0.5, trailingWidth: labels / 2))
    }

    func testAnUnknownWidthKeepsThemBeside() {
        XCTAssertFalse(PlaybackScrubberFit.labelsGoUnderBar(rowWidth: nil, leadingWidth: 500, trailingWidth: 500))
        XCTAssertFalse(PlaybackScrubberFit.labelsGoUnderBar(rowWidth: .infinity, leadingWidth: 500, trailingWidth: 500))
    }

    func testTheWidestTimeLeftIsAtLeastAsLongAsAnyItCountsDownThrough() {
        let totals: [Double] = [30, 300, 564, 1_500, 3_600, 3_900, 14_400]
        for total in totals {
            let widest = ListeningTimeEstimate(totalSeconds: total, remainingSeconds: total,
                                               charactersPerSecondAtNormalSpeed: 15, basis: .measured).compactRemainingTextWidest
            var remaining = total
            while remaining >= 0 {
                let shown = ListeningTimeEstimate(totalSeconds: total, remainingSeconds: remaining,
                                                  charactersPerSecondAtNormalSpeed: 15, basis: .measured).compactRemainingText
                XCTAssertGreaterThanOrEqual(widest.count, shown.count, "total \(total), remaining \(remaining): \(shown) vs \(widest)")
                remaining -= 30
            }
        }
    }
}
