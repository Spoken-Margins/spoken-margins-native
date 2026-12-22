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
        XCTAssertEqual(lift(held, paneRoom: floor), lane, "never under Next Margin's lane")
        XCTAssertEqual(lift(held, pillLane: 0, paneRoom: floor - 20), 0)
        XCTAssertEqual(lift(held, paneRoom: 0), 150, "before the pane is measured")
    }

    func testMeasuresThatAreNotHeightsCountAsNone() {
        var held = FloatingCardsLift()
        for height in [-4, .nan, .infinity] as [Double] {
            held.bandsMeasured(height)
            XCTAssertEqual(held.heldBands, 0)
        }
    }
}
