import SessionKit
import XCTest

final class NextMarginPillCornerTests: XCTestCase {
    func testThePillStartsPastTheNoteButtonAndItsGap() {
        XCTAssertEqual(NextMarginPillCorner.pillLeading, 76)
    }

    func testTheWindowsWidthAloneDecidesTheCapAndTheWords() {
        let rows: [(width: Double, caps: Bool, short: Bool)] = [
            (0, false, false), (320, true, true), (359.5, true, true), (360, true, false), (375, true, false),
            (399.5, true, false), (400, false, false), (402, false, false), (1024, false, false),
        ]
        for row in rows {
            let corner = NextMarginPillCorner(windowWidth: row.width)
            XCTAssertEqual(corner.capsAtXXLarge, row.caps, "\(row.width)")
            XCTAssertEqual(corner.shortensNextWords, row.short, "\(row.width)")
        }
    }
}
