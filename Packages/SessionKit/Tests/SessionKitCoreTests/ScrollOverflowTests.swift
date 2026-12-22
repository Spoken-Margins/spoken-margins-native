import XCTest
@testable import SessionKit

/// Which edges of a pinned card's scrolling words fade (#5707): the edge with more words, and only that edge.
final class ScrollOverflowTests: XCTestCase {
    /// The Test Desk's case on 2d259c93c: an iPhone SE at xxxLarge, the run-up card's words taller than their room. At the
    /// top of the scroll the detail line is below the visible part, so the bottom fades and the top doesn't.
    func testWordsTallerThanTheirRoomFadeAtTheBottomOnly() {
        let edges = ScrollOverflow(contentHeight: 150, visibleMinY: 0, visibleHeight: 104)
        XCTAssertFalse(edges.above)
        XCTAssertTrue(edges.below)
    }

    func testHalfwayDownBothEdgesFade() {
        let edges = ScrollOverflow(contentHeight: 150, visibleMinY: 20, visibleHeight: 104)
        XCTAssertTrue(edges.above)
        XCTAssertTrue(edges.below)
    }

    func testScrolledToTheEndOnlyTheTopFades() {
        let edges = ScrollOverflow(contentHeight: 150, visibleMinY: 46, visibleHeight: 104)
        XCTAssertTrue(edges.above)
        XCTAssertFalse(edges.below, "the last line is whole: nothing below it")
    }

    func testWordsThatFitDoNotFade() {
        XCTAssertEqual(
            ScrollOverflow(contentHeight: 104, visibleMinY: 0, visibleHeight: 104),
            ScrollOverflow(above: false, below: false, visibleHeight: 104))
    }

    func testRoundingIsNotWords() {
        let edges = ScrollOverflow(contentHeight: 104.4, visibleMinY: 0.3, visibleHeight: 104)
        XCTAssertFalse(edges.above)
        XCTAssertFalse(edges.below)
    }

    /// A bounce past either end shows nothing beyond it.
    func testABounceFadesNeitherEdgeItPassed() {
        let pulledDown = ScrollOverflow(contentHeight: 150, visibleMinY: -30, visibleHeight: 104)
        XCTAssertFalse(pulledDown.above)
        XCTAssertTrue(pulledDown.below)
        let pulledUp = ScrollOverflow(contentHeight: 150, visibleMinY: 80, visibleHeight: 104)
        XCTAssertTrue(pulledUp.above)
        XCTAssertFalse(pulledUp.below)
    }

    func testTheFadeIsALineAndNeverMoreThanAQuarterOfTheRoom() {
        XCTAssertEqual(ScrollOverflow(above: false, below: true, visibleHeight: 104).fadeLength(lineHeight: 22), 22)
        XCTAssertEqual(ScrollOverflow(above: true, below: true, visibleHeight: 60).fadeLength(lineHeight: 22), 15)
        XCTAssertEqual(ScrollOverflow.none.fadeLength(lineHeight: 22), 0)
    }
}
