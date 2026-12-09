@testable import SessionKit
import XCTest

/// The item screen's Margins pill words (#5533): the Library row's own, hidden while a friend's intro counts.
final class ItemMarginsPillTests: XCTestCase {
    func testTheWords() {
        XCTAssertNil(ItemMarginsPill.text(ownCount: 0, friendIntroShowing: false))
        XCTAssertEqual(ItemMarginsPill.text(ownCount: 1, friendIntroShowing: false), "1 Margin")
        XCTAssertEqual(ItemMarginsPill.text(ownCount: 3, friendIntroShowing: false), "3 Margins")
        XCTAssertEqual(ItemMarginsPill.text(ownCount: 3, friendIntroShowing: false), LibraryRowWording.marginCountLine(3))
    }

    func testAFriendsIntroHidesThePill() {
        XCTAssertNil(ItemMarginsPill.text(ownCount: 3, friendIntroShowing: true))
        XCTAssertNil(ItemMarginsPill.text(ownCount: 0, friendIntroShowing: true))
    }
}
