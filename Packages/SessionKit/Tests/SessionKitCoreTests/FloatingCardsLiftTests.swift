import XCTest
@testable import SessionKit

/// #6512, audit on 3a07e6b: the cards floating over Now sit clear of Next Margin and of the bands at the pane's bottom.
final class FloatingCardsLiftTests: XCTestCase {
    private let floor = PlayerSplitLayout.pinnedCardFloor + PlayerSplitLayout.pinnedCardPadding
    private let lane = NextMarginPillClearance.points

    private func lift(_ held: FloatingCardsLift, pillLane: Double? = nil, paneRoom: Double = 420) -> Double {
        held.points(pillLane: pillLane ?? lane, paneRoom: paneRoom, cardFloor: floor)
    }

    func testWithNoBandTheCardsSitAboveNextMarginsLane() {
        XCTAssertEqual(lift(FloatingCardsLift()), lane)
        XCTAssertEqual(lift(FloatingCardsLift(), pillLane: 0), 0)
    }

    func testTheCardsClearBackToPlayingWhicheverComesFirst() {
        var bandFirst = FloatingCardsLift()
        bandFirst.bandsMeasured(82)
        bandFirst.cardsMeasured(180)
        XCTAssertEqual(lift(bandFirst), 82)

        var cardFirst = FloatingCardsLift()
        cardFirst.cardsMeasured(180)
        cardFirst.bandsMeasured(82)
        XCTAssertEqual(lift(cardFirst), 82)
        XCTAssertEqual(lift(cardFirst, pillLane: 0), 82, "with no pill over the pane the band alone lifts the cards")
    }

    func testABandShorterThanTheLaneNeverLowersTheCards() {
        var held = FloatingCardsLift()
        held.cardsMeasured(180)
        held.bandsMeasured(50)
        XCTAssertEqual(lift(held), lane)
    }

    func testTheBandLeavingOnItsOwnMovesNoCard() {
        var held = FloatingCardsLift()
        held.cardsMeasured(180)
        held.bandsMeasured(82)
        held.bandsMeasured(0)
        XCTAssertEqual(lift(held), 82)
        held.cardsMeasured(0)
        XCTAssertEqual(lift(held), lane, "the next card starts from what stands there then")
    }

    func testAShortPaneKeepsTheCardsFloorBeforeTheBandIsCleared() {
        var held = FloatingCardsLift()
        held.cardsMeasured(180)
        held.bandsMeasured(150)
        XCTAssertEqual(lift(held, paneRoom: floor + 150), 150)
        XCTAssertEqual(lift(held, paneRoom: floor + 100), 100)
        XCTAssertEqual(lift(held, paneRoom: floor), 0, "Next Margin's lane gives way too, or the card's buttons are cut")
        XCTAssertEqual(lift(FloatingCardsLift(), paneRoom: floor + 13), 13)
        XCTAssertEqual(lift(held, pillLane: 0, paneRoom: floor - 20), 0)
        XCTAssertEqual(lift(held, paneRoom: 0), 150, "before the pane is measured")
    }

    // MARK: - The cards' cap (the look on 53db996)

    private func cap(slot: Double, pane: Double, lift: Double, others: Double = 0, floor: Double = 196) -> Double {
        FloatingCardsLift.cardsCap(slotCap: slot, paneRoom: pane, lift: lift, others: others, cardFloor: floor)
    }

    /// Upright the slot may take the whole pane, so the lift has to come out of the cap: a card told 404 pt over a 74 pt
    /// band lost its bottom 74 pt, Dismiss included.
    func testTheCapGivesUpTheLift() {
        XCTAssertEqual(cap(slot: 404, pane: 404, lift: 74), 330)
        XCTAssertEqual(cap(slot: 404, pane: 404, lift: 74, others: 60), 270)
    }

    /// In the landscape split the slot's share already leaves a quarter of the pane, so the lift comes out of that first.
    func testInTheSplitTheShareStandsWhileTheLiftFitsBesideIt() {
        XCTAssertEqual(cap(slot: 223, pane: 306, lift: 60), 223)
        XCTAssertEqual(cap(slot: 223, pane: 266, lift: 60), 206)
    }

    func testTheFollowCardAndTheTagGiveWayBeforeTheCardsButtons() {
        XCTAssertEqual(cap(slot: 404, pane: 404, lift: 74, others: 200), 196)
    }

    func testTheCapNeverOutgrowsTheSlotOrTheRoom() {
        for pane in stride(from: 120.0, through: 420, by: 20) {
            for slot in [pane, max(pane * 0.75, floor)] {
                for textFloor in [164.0, 196, 241] {
                    var held = FloatingCardsLift()
                    held.cardsMeasured(180)
                    held.bandsMeasured(74)
                    let needed = min(textFloor, slot)
                    let lifted = held.points(pillLane: lane, paneRoom: pane, cardFloor: needed)
                    let capped = cap(slot: slot, pane: pane, lift: lifted, floor: needed)
                    let place = "pane \(pane), slot \(slot), floor \(textFloor)"
                    XCTAssertLessThanOrEqual(capped, slot, place)
                    XCTAssertLessThanOrEqual(capped + lifted, pane + 0.001, place)
                    XCTAssertGreaterThanOrEqual(capped + 0.001, min(needed, pane), place)
                }
            }
        }
    }

    func testBeforeThePaneIsMeasuredTheCapIsTheSlots() {
        XCTAssertEqual(cap(slot: 300, pane: 0, lift: 60), 300)
    }

    func testTheTextFloorHoldsAHeadlineAndTwoButtonRows() {
        XCTAssertEqual(PlayerSplitLayout.pinnedCardFloor(headlineLine: 63, loudLine: 63, quietLine: 59), 201)
        XCTAssertEqual(PlayerSplitLayout.pinnedCardFloor(headlineLine: 48, loudLine: 48, quietLine: 43), 156, "a row is never under 44 pt")
        XCTAssertEqual(PlayerSplitLayout.pinnedCardFloor(headlineLine: 10, loudLine: 10, quietLine: 10), PlayerSplitLayout.pinnedCardFloor)
    }

    func testMeasuresThatAreNotHeightsCountAsNone() {
        var held = FloatingCardsLift()
        for height in [-4, .nan, .infinity] as [Double] {
            held.bandsMeasured(height)
            XCTAssertEqual(held.heldBands, 0)
        }
    }

    /// #6490 on the floating cards: at accessibility sizes the card leaves the two-line pill its 80 pt.
    func testAtAccessibilitySizesTheCardsLeaveTheTallerPillItsRoom() {
        XCTAssertEqual(FloatingCardsLift.pillLane(isAccessibilitySize: false), NextMarginPillClearance.points)
        XCTAssertEqual(FloatingCardsLift.pillLane(isAccessibilitySize: true), PlayerSplitLayout.pinnedCardPillRoom)
    }

    /// An iPhone SE upright at accessibility5: #6490's 80 pt for the pill left the card less than its two buttons.
    func testThePillsRoomNeverSqueezesTheCardUnderItsHeadlineAndButtons() {
        func cap(_ pane: Double) -> Double {
            PlayerSplitLayout.pinnedCardMaxContentHeight(visiblePane: pane, pillRoom: PlayerSplitLayout.pinnedCardPillRoom,
                                                         textFloor: 190)
        }
        XCTAssertEqual(cap(220), 180, accuracy: 0.001)
        XCTAssertEqual(cap(184), 144, accuracy: 0.001, "no taller than the pane less the card's padding")
        XCTAssertEqual(cap(400), 280, accuracy: 0.001, "a tall pane keeps the pill's room")
    }
}
