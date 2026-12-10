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
            totalCount: total, shownCount: shown, shownFriends: .none, hasFriendsMargins: friends, columnNamesItem: column, isAccessibilitySize: large)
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

    /// The Design keeps the count under the filter at every size; only Autoplay moves at accessibility sizes. The app caps
    /// the count's words there (audit on 12a86c7), and the hosted look checks it sits above the first Margin.
    func testAtAccessibilitySizesTheCountStaysAndOnlyAutoplayMoves() {
        let large = decide(friends: true, large: true)
        XCTAssertEqual(large.count, "2 Margins")
        XCTAssertEqual(large.autoplay, .listEnd)
        XCTAssertEqual(decide(total: 3, shown: 0, large: true).count, "0 Margins", "above \"No Margins in this filter.\"")
        XCTAssertNil(decide(total: 0, shown: 0, large: true).count, "no count for an item with none")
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
