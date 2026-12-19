import XCTest
@testable import SessionKit

/// #6512: a card or line that arrives on its own while a screen shows waits for the next visit, so it never pushes the
/// rows under it while the listener reaches for one.
final class ArrivalHoldLedgerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_000)
    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    func testPresentWhenTheVisitStartsShows() {
        var ledger = ArrivalHoldLedger()
        ledger.begin(at: at(0))
        XCTAssertEqual(ledger.decide("card", isPresent: true, at: at(0)), .show)
        XCTAssertEqual(ledger.decide("card", isPresent: true, at: at(5)), .show)
    }

    func testArrivingWhileTheScreenIsStillOpeningShows() {
        var ledger = ArrivalHoldLedger()
        ledger.begin(at: at(0))
        XCTAssertEqual(ledger.decide("card", isPresent: false, at: at(0)), .hide)
        XCTAssertEqual(ledger.decide("card", isPresent: true, at: at(0.3)), .show)
        XCTAssertEqual(ledger.decide("card", isPresent: true, at: at(4)), .show)
    }

    func testArrivingLaterWaitsForTheNextVisit() {
        var ledger = ArrivalHoldLedger()
        ledger.begin(at: at(0))
        XCTAssertEqual(ledger.decide("card", isPresent: false, at: at(0)), .hide)
        XCTAssertEqual(ledger.decide("card", isPresent: true, at: at(2)), .hide)
        XCTAssertEqual(ledger.decide("card", isPresent: true, at: at(30)), .hide)
        ledger.end()
        ledger.begin(at: at(60))
        XCTAssertEqual(ledger.decide("card", isPresent: true, at: at(60)), .show)
    }

    func testARowFirstDrawnLateWithItsLineThereShowsIt() {
        // A list row scrolled into view after the opening: its line was there all along (audit on e3c9807).
        var ledger = ArrivalHoldLedger()
        ledger.begin(at: at(0))
        XCTAssertEqual(ledger.decide("line", isPresent: true, keepsRoomWhenGone: true, at: at(3)), .show)
        XCTAssertEqual(ledger.decide("line", isPresent: true, keepsRoomWhenGone: true, at: at(5)), .show)
    }

    func testARowFirstDrawnLateHoldsWhatArrivesAfterIt() {
        var ledger = ArrivalHoldLedger()
        ledger.begin(at: at(0))
        XCTAssertEqual(ledger.decide("card", isPresent: false, at: at(3)), .hide)
        XCTAssertEqual(ledger.decide("card", isPresent: true, at: at(5)), .hide)
    }

    func testABodyBeforeTheAppearanceStartsTheVisit() {
        var ledger = ArrivalHoldLedger()
        XCTAssertEqual(ledger.decide("card", isPresent: false, at: at(0)), .hide)
        XCTAssertEqual(ledger.decide("card", isPresent: true, at: at(2)), .hide)
    }

    func testALineLeavingOnItsOwnKeepsItsRoomUntilTheVisitEnds() {
        var ledger = ArrivalHoldLedger()
        ledger.begin(at: at(0))
        XCTAssertEqual(ledger.decide("line", isPresent: true, keepsRoomWhenGone: true, at: at(0)), .show)
        XCTAssertEqual(ledger.decide("line", isPresent: false, keepsRoomWhenGone: true, at: at(3)), .keepRoom)
        XCTAssertEqual(ledger.decide("line", isPresent: false, keepsRoomWhenGone: true, at: at(9)), .keepRoom)
        // Back into its own room in the same visit: it shows again.
        XCTAssertEqual(ledger.decide("line", isPresent: true, keepsRoomWhenGone: true, at: at(12)), .show)
        ledger.end()
        ledger.begin(at: at(60))
        XCTAssertEqual(ledger.decide("line", isPresent: false, keepsRoomWhenGone: true, at: at(60)), .hide)
    }

    func testADismissedCardCollapsesAndANewOneWaits() {
        var ledger = ArrivalHoldLedger()
        ledger.begin(at: at(0))
        XCTAssertEqual(ledger.decide("card", isPresent: true, at: at(0)), .show)
        XCTAssertEqual(ledger.decide("card", isPresent: false, at: at(5)), .hide)
        XCTAssertEqual(ledger.decide("card", isPresent: true, at: at(8)), .hide)
    }

    func testLeavingWhileStillOpeningTakesNoRoom() {
        var ledger = ArrivalHoldLedger()
        ledger.begin(at: at(0))
        XCTAssertEqual(ledger.decide("line", isPresent: true, keepsRoomWhenGone: true, at: at(0)), .show)
        XCTAssertEqual(ledger.decide("line", isPresent: false, keepsRoomWhenGone: true, at: at(0.2)), .hide)
    }

    func testKeysAreIndependent() {
        var ledger = ArrivalHoldLedger()
        ledger.begin(at: at(0))
        XCTAssertEqual(ledger.decide("a", isPresent: true, at: at(0)), .show)
        XCTAssertEqual(ledger.decide("b", isPresent: false, at: at(0)), .hide)
        XCTAssertEqual(ledger.decide("b", isPresent: true, at: at(2)), .hide)
        XCTAssertEqual(ledger.decide("a", isPresent: true, at: at(2)), .show)
    }

    func testWithoutHoldingAnArrivalShowsAndStillKeepsItsRoomWhenItLeaves() {
        var ledger = ArrivalHoldLedger()
        ledger.begin(at: at(0))
        XCTAssertEqual(ledger.decide("block", isPresent: false, keepsRoomWhenGone: true, holdsArrivals: false, at: at(0)), .hide)
        XCTAssertEqual(ledger.decide("block", isPresent: true, keepsRoomWhenGone: true, holdsArrivals: false, at: at(3)), .show)
        XCTAssertEqual(ledger.decide("block", isPresent: false, keepsRoomWhenGone: true, holdsArrivals: false, at: at(6)), .keepRoom)
    }
}
