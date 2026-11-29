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

    // MARK: - #5458 follow-up: the transport and the rows under it stay in view

    func testTheFloorReachesUpToTheMarkedRow() {
        // Rows 420 pt tall with the transport starting 180 pt down: the floor is the 240 pt from there to the bottom.
        XCTAssertEqual(BoundedDockHeight.keepInViewFloor(content: 420, keepFrom: 180), 240, accuracy: 0.001)
    }

    func testTheFloorIsNeverUnderTheFixedFloor() {
        XCTAssertEqual(BoundedDockHeight.keepInViewFloor(content: 420, keepFrom: 400), 96, accuracy: 0.001)
    }

    func testWithNoMarkOrMeasureTheFloorIsTheFixedOne() {
        XCTAssertEqual(BoundedDockHeight.keepInViewFloor(content: 420, keepFrom: nil), 96, accuracy: 0.001)
        XCTAssertEqual(BoundedDockHeight.keepInViewFloor(content: 0, keepFrom: 180), 96, accuracy: 0.001)
        XCTAssertEqual(BoundedDockHeight.keepInViewFloor(content: 420, keepFrom: 500), 96, accuracy: 0.001)
        // First layout pass of a player opened in landscape read 0 (Test Desk, #5458): unmeasured, not "whole content".
        XCTAssertEqual(BoundedDockHeight.keepInViewFloor(content: 420, keepFrom: 0), 96, accuracy: 0.001)
        XCTAssertEqual(BoundedDockHeight.keepInViewFloor(content: 420, keepFrom: -3), 96, accuracy: 0.001)
    }

    func testLandscapeAtTheLargestSizeShowsEverythingFromTheTransportDown() {
        // The Test Desk case: half of a 375 pt landscape window less an 82 pt pinned switch left 105.5 pt, under the
        // 240 pt from the transport down, so play/pause scrolled out of view. The rows now get the 240 pt.
        let floor = BoundedDockHeight.keepInViewFloor(content: 420, keepFrom: 180)
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 420, container: 375, pinned: 82, floor: floor), 240, accuracy: 0.001)
    }

    func testPortraitWithRoomKeepsTheCap() {
        let floor = BoundedDockHeight.keepInViewFloor(content: 420, keepFrom: 180)
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 420, container: 852, pinned: 82, floor: floor), 344, accuracy: 0.001)
    }

    func testTheFloorNeverPushesThePinnedHeaderOffTheWindow() {
        // A 100 pt switch in a 375 pt window with 320 pt from the transport down: the rows get the 275 pt left, so the
        // switch stays on screen and the rows scroll.
        let floor = BoundedDockHeight.keepInViewFloor(content: 500, keepFrom: 180)
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 500, container: 375, pinned: 100, floor: floor), 275, accuracy: 0.001)
    }
}

