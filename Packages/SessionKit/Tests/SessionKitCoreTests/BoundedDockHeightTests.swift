import XCTest
@testable import SessionKit

/// #1933: at the largest text sizes the pinned playback dock filled half the screen and squeezed the Now view.
final class BoundedDockHeightTests: XCTestCase {
    func testADockThatFitsKeepsItsOwnHeight() {
        XCTAssertEqual(BoundedDockHeight.height(content: 200, container: 844), 200, accuracy: 0.001)
    }

    func testATallDockStopsAtTheCap() {
        // A dock measuring 500 pt on a 6.1-inch phone: held to half the screen, so the Now view keeps the rest.
        XCTAssertEqual(BoundedDockHeight.height(content: 500, container: 844), 422, accuracy: 0.001)
    }

    func testAnIPhoneSELeavesTheNowViewAtLeastAThirdOfTheScreen() {
        let screen = 667.0
        let dock = BoundedDockHeight.height(content: 500, container: screen)
        XCTAssertGreaterThanOrEqual(screen - dock, screen / 3)
    }

    func testBeforeTheFirstMeasureTheDockTakesTheCapSoItDoesNotCollapse() {
        XCTAssertEqual(BoundedDockHeight.height(content: 0, container: 844), 422, accuracy: 0.001)
    }

    func testAnUnknownContainerDoesNotConstrainTheDock() {
        XCTAssertEqual(BoundedDockHeight.height(content: 380, container: 0), 380, accuracy: 0.001)
        XCTAssertEqual(BoundedDockHeight.height(content: 0, container: 0), 0, accuracy: 0.001)
    }

    // MARK: - #5458: the pane switch is pinned above the scrolling rows

    func testThePinnedHeaderComesOutOfTheCapOnAnIPhoneSE() {
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 500, container: 667, pinned: 60), 273.5, accuracy: 0.001)
    }

    func testScrollingRowsThatFitKeepTheirOwnHeight() {
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 200, container: 667, pinned: 60), 200, accuracy: 0.001)
    }

    func testLandscapeLeavesTheRowsWhatIsLeftOfTheCap() {
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 500, container: 375, pinned: 60), 127.5, accuracy: 0.001)
    }

    func testTheRowsNeverGetLessThanTheFloor() {
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 500, container: 300, pinned: 80), 96, accuracy: 0.001)
    }

    func testBeforeTheFirstMeasureTheRowsTakeWhatIsLeftOfTheCap() {
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 0, container: 667, pinned: 60), 273.5, accuracy: 0.001)
    }

    func testTheWholeDockStaysUnderTheCapWhenTheFloorIsNotReached() {
        let container = 852.0, pinned = 70.0
        let rows = BoundedDockHeight.scrollingHeight(content: 900, container: container, pinned: pinned)
        XCTAssertLessThanOrEqual(rows + pinned, container * BoundedDockHeight.maxFraction + 0.001)
    }
}

