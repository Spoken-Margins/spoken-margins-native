import Foundation
@testable import SessionKit
import XCTest

/// #5623, #5775: the player's Margins pane repeated the item's title on its side, said "Margins: 0" beside an empty pane
/// that pointed at "the controls below" (they were to the left), and at accessibility5 put Autoplay between the count and
/// the first Margin.
final class MarginsPaneHeaderTests: XCTestCase {
    private func decide(total: Int = 2, shown: Int = 2, friends: Bool = false, column: Bool = false, large: Bool = false)
        -> MarginsPaneHeader {
        MarginsPaneHeader.decide(
            totalCount: total, shownCount: shown, hasFriendsMargins: friends, columnNamesItem: column, isAccessibilitySize: large)
    }

    func testNoMarginsShowsTheOutlineAndNoCount() {
        let header = decide(total: 0, shown: 0)
        XCTAssertTrue(header.showsEmptyOutline)
        XCTAssertNil(header.count)
        XCTAssertFalse(header.showsFilterEmptyLine)
        XCTAssertEqual(header.autoplay, .hidden)
    }

    func testOwnMarginsOnlyCountInWordsWithNoAutoplay() {
        let header = decide(total: 2, shown: 2)
        XCTAssertEqual(header.count, "2 Margins")
        XCTAssertFalse(header.showsEmptyOutline)
        XCTAssertEqual(header.autoplay, .hidden)
    }

    func testAFriendsMarginPutsAutoplayOnTheCountLineAndAtTheListsEndAtAccessibilitySizes() {
        XCTAssertEqual(decide(friends: true).autoplay, .countLine)
        XCTAssertEqual(decide(friends: true, large: true).autoplay, .listEnd)
    }

    /// Branch-t3 on e2e7ea8: at accessibility5 the count's own 51 pt line still left the first Margin's row 20 pt past a
    /// 260 pt pane on its side and an iPhone SE's 240 pt list upright. At these sizes the count goes to the list's end
    /// with Autoplay, which the Design moved there for the same reason.
    func testAtAccessibilitySizesTheCountGoesToTheListsEnd() {
        XCTAssertFalse(decide().countAtListEnd)
        XCTAssertFalse(decide(friends: true).countAtListEnd)
        let large = decide(large: true)
        XCTAssertTrue(large.countAtListEnd)
        XCTAssertEqual(large.count, "2 Margins", "the count moves, it isn't dropped")
        XCTAssertTrue(decide(friends: true, large: true).countAtListEnd)
        XCTAssertFalse(decide(total: 0, shown: 0, large: true).countAtListEnd, "no count for an item with none")
    }

    func testTheCountFollowsTheFilterAndAnEmptyFilterSaysSo() {
        let header = decide(total: 3, shown: 0, friends: true)
        XCTAssertEqual(header.count, "0 Margins")
        XCTAssertTrue(header.showsFilterEmptyLine)
        XCTAssertFalse(header.showsEmptyOutline)
        XCTAssertEqual(decide(total: 3, shown: 1).count, "1 Margin")
    }

    func testTheTitleIsLeftToTheColumnOnItsSideAndOutAtAccessibilitySizes() {
        XCTAssertTrue(decide().showsTitle, "upright at standard size the pane names the item")
        XCTAssertFalse(decide(column: true).showsTitle, "the split's column already names it")
        XCTAssertFalse(decide(large: true).showsTitle)
    }

    func testCountWords() {
        XCTAssertEqual(MarginsPaneHeader.countWords(0), "0 Margins")
        XCTAssertEqual(MarginsPaneHeader.countWords(1), "1 Margin")
        XCTAssertEqual(MarginsPaneHeader.countWords(12), "12 Margins")
    }
}
