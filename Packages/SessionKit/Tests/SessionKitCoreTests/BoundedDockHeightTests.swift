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

    // MARK: - #5483: an iPhone SE in landscape at accessibility3 and 5

    func testTheFloorLeavesTheNowPaneItsReserve() {
        // An iPhone SE in landscape at accessibility3 (branch-t3 on 4dc23f9): 311 pt under a 64 pt navigation bar, a
        // 62 pt pinned switch and 175 pt from the transport down. The floor wants all 249 pt left; the reserve keeps
        // its share for the Now pane, and the rows from the transport down scroll with play/pause at the top.
        let floor = BoundedDockHeight.keepInViewFloor(content: 400, keepFrom: 225)
        let rows = BoundedDockHeight.scrollingHeight(content: 400, container: 311, pinned: 62, floor: floor,
                                                     reserve: BoundedDockHeight.nowPaneReserve)
        XCTAssertEqual(rows, 311 - 62 - BoundedDockHeight.nowPaneReserve, accuracy: 0.001)
        XCTAssertGreaterThan(rows, BoundedDockHeight.scrollingFloor)
        // At accessibility5 the switch is 68 pt (78 pt pinned): the reserve still holds above the play/pause floor.
        let rows5 = BoundedDockHeight.scrollingHeight(content: 420, container: 311, pinned: 78,
                                                      floor: BoundedDockHeight.keepInViewFloor(content: 420, keepFrom: 229),
                                                      reserve: BoundedDockHeight.nowPaneReserve)
        XCTAssertEqual(311 - 78 - rows5, BoundedDockHeight.nowPaneReserve, accuracy: 0.001)
        XCTAssertGreaterThan(rows5, BoundedDockHeight.scrollingFloor)
    }

    // MARK: - #5514: the Now pane holds Back to playing and a row above it

    func testTheReserveHoldsBackToPlayingAndARowAboveIt() {
        // At 72 pt the 66 pt band left 6 pt of page on an iPhone SE in landscape at accessibility3 and 5.
        XCTAssertGreaterThanOrEqual(BoundedDockHeight.nowPaneReserve,
                                    BoundedDockHeight.backToPlayingBandMost + BoundedDockHeight.tapTarget)
        XCTAssertEqual(BoundedDockHeight.backToPlayingBandMost, 66)
        XCTAssertEqual(BoundedDockHeight.tapTarget, 44)
    }

    func testTheReserveNeverSqueezesPlayPauseUnderTheFixedFloor() {
        let floor = BoundedDockHeight.keepInViewFloor(content: 400, keepFrom: 147)
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 400, container: 300, pinned: 150, floor: floor,
                                                         reserve: BoundedDockHeight.nowPaneReserve), 96, accuracy: 0.001)
        // Nor past the window: with less than the fixed floor left, the rows get what is left.
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 400, container: 200, pinned: 150, floor: floor,
                                                         reserve: BoundedDockHeight.nowPaneReserve), 50, accuracy: 0.001)
    }

    func testTheReserveChangesNothingUnderTheCap() {
        // Portrait, and landscape on a larger phone where the rows from the transport down fit beside the reserve.
        let floor = BoundedDockHeight.keepInViewFloor(content: 420, keepFrom: 180)
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 420, container: 852, pinned: 82, floor: floor,
                                                         reserve: BoundedDockHeight.nowPaneReserve), 344, accuracy: 0.001)
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 420, container: 500, pinned: 82, floor: floor,
                                                         reserve: BoundedDockHeight.nowPaneReserve), 240, accuracy: 0.001)
    }

    func testRowsThatFitRestAtTheBottom() {
        XCTAssertEqual(BoundedDockHeight.scrollAnchorY(content: 200, visible: 200, keepFrom: 80), 1)
        // The rows from the transport down fit exactly: the bottom anchor shows the transport's top at the view's top.
        XCTAssertEqual(BoundedDockHeight.scrollAnchorY(content: 400, visible: 253, keepFrom: 147), 1, accuracy: 0.001)
        XCTAssertEqual(BoundedDockHeight.scrollAnchorY(content: 400, visible: 300, keepFrom: 147), 1)
    }

    func testRowsThatDontFitRestWithPlayPauseAtTheTop() {
        // branch-t3 on 43d7cb4: at accessibility5 play/pause sat 54 pt under the switch with the bottom anchor.
        let y = BoundedDockHeight.scrollAnchorY(content: 400, visible: 199, keepFrom: 147)
        XCTAssertLessThan(y, 1)
        // The scroll offset is y × (content − visible), and it puts the transport's top at the view's top.
        XCTAssertEqual(y * (400 - 199), 147, accuracy: 0.001)
    }

    func testWithNoMarkOrMeasureTheRowsRestAtTheBottom() {
        XCTAssertEqual(BoundedDockHeight.scrollAnchorY(content: 400, visible: 199, keepFrom: nil), 1)
        XCTAssertEqual(BoundedDockHeight.scrollAnchorY(content: 400, visible: 199, keepFrom: 0), 1)
        XCTAssertEqual(BoundedDockHeight.scrollAnchorY(content: 400, visible: 0, keepFrom: 147), 1)
        XCTAssertEqual(BoundedDockHeight.scrollAnchorY(content: 0, visible: 199, keepFrom: 147), 1)
        XCTAssertEqual(BoundedDockHeight.scrollAnchorY(content: 400, visible: 199, keepFrom: 420), 1)
    }

    func testKeepClearIsNeverTakenEvenByThePlayPauseFloor() {
        // A container 10 pt taller than the room under the navigation bar: that 10 pt is never the dock's.
        let floor = BoundedDockHeight.keepInViewFloor(content: 400, keepFrom: 147)
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 400, container: 329, pinned: 90, floor: floor,
                                                         reserve: BoundedDockHeight.nowPaneReserve, keepClear: 10),
                       329 - 90 - 10 - BoundedDockHeight.nowPaneReserve, accuracy: 0.001)
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 400, container: 200, pinned: 90, floor: floor,
                                                         reserve: BoundedDockHeight.nowPaneReserve, keepClear: 30), 80, accuracy: 0.001)
    }

    // MARK: - #5483: a card pinned over the panes

    func testTheDockGivesWayToACardOnAShortWindow() {
        // An iPhone SE in landscape at accessibility3 (audit on 6656c1f): 259 pt under the bar, a 60 pt switch with its
        // gaps, 222 pt from the transport down. A friend's card with stacked buttons needs about 144 pt.
        XCTAssertTrue(BoundedDockHeight.yieldsToCard(cardShowing: true, rowsFromKeep: 222, available: 259, pinned: 60))
        XCTAssertFalse(BoundedDockHeight.yieldsToCard(cardShowing: false, rowsFromKeep: 222, available: 259, pinned: 60))
    }

    func testTheDockKeepsItsShapeWithACardWhereTheRowsFit() {
        // Portrait on an iPhone SE: 579 pt under the bar.
        XCTAssertFalse(BoundedDockHeight.yieldsToCard(cardShowing: true, rowsFromKeep: 222, available: 579, pinned: 60))
        // Not measured yet.
        XCTAssertFalse(BoundedDockHeight.yieldsToCard(cardShowing: true, rowsFromKeep: 0, available: 259, pinned: 60))
        XCTAssertFalse(BoundedDockHeight.yieldsToCard(cardShowing: true, rowsFromKeep: 222, available: 0, pinned: 60))
    }

    func testKeepClearChangesNothingUnderTheCap() {
        let floor = BoundedDockHeight.keepInViewFloor(content: 420, keepFrom: 180)
        XCTAssertEqual(BoundedDockHeight.scrollingHeight(content: 420, container: 852, pinned: 82, floor: floor,
                                                         reserve: BoundedDockHeight.nowPaneReserve, keepClear: 120), 344, accuracy: 0.001)
    }

    // MARK: - #6512: the Now pane keeps the floating cards' floor

    func testTheNowPaneKeepsTheFloatingCardsFloorAndTheLiftAboveNextMargin() {
        let floor = PlayerSplitLayout.pinnedCardFloor + PlayerSplitLayout.pinnedCardPadding
        XCTAssertEqual(BoundedDockHeight.nowPaneReserve(floatingCardLift: 60), floor + 60, accuracy: 0.001)
        XCTAssertEqual(BoundedDockHeight.nowPaneReserve(floatingCardLift: 0), floor, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(BoundedDockHeight.nowPaneReserve(floatingCardLift: 0), BoundedDockHeight.nowPaneReserve,
                                    "Back to playing's band must still fit")
        XCTAssertEqual(BoundedDockHeight.nowPaneReserve(floatingCardLift: -10), floor, accuracy: 0.001)
    }

    /// Upright on an iPhone SE at accessibility5 (about 600 pt under the bar, a 78 pt pinned switch, 350 pt from the
    /// transport down): with the old 116 pt reserve the dock left the pane 116 pt and the 160 pt stack and the 60 pt lift
    /// rose past the pane's top (audit on a3656c9). With the floating reserve, the pane holds them. Play/pause's fixed
    /// floor still comes first in a window too short for both.
    func testTheDockLeavesTheFloatingStackRoomUprightOnAnIPhoneSEAtAccessibility5() {
        let container = 600.0, pinned = 78.0, lift = 60.0
        let stack = PlayerSplitLayout.pinnedCardFloor + PlayerSplitLayout.pinnedCardPadding + lift
        let old = BoundedDockHeight.scrollingHeight(content: 420, container: container, pinned: pinned, floor: 350,
                                                    reserve: BoundedDockHeight.nowPaneReserve)
        XCTAssertLessThan(container - pinned - old, stack, "the case this guards: the old reserve left less than the stack")
        let rows = BoundedDockHeight.scrollingHeight(content: 420, container: container, pinned: pinned, floor: 350,
                                                     reserve: BoundedDockHeight.nowPaneReserve(floatingCardLift: lift))
        XCTAssertGreaterThanOrEqual(container - pinned - rows + 0.001, stack)
        XCTAssertGreaterThanOrEqual(rows, BoundedDockHeight.scrollingFloor)
    }
}
