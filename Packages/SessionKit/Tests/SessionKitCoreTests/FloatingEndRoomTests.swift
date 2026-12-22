import XCTest
@testable import SessionKit

/// #6512, audit on a3656c9: the page's end room for floating cards follows the tallest they have been this visit, so a
/// card leaving on its own never shortens the page under a listener scrolled to its end.
final class FloatingEndRoomTests: XCTestCase {
    func testTheRoomGrowsWithACardThatComes() {
        var room = FloatingEndRoom()
        room.measured(0)
        XCTAssertEqual(room.points, 0)
        room.measured(180)
        XCTAssertEqual(room.points, 180)
    }

    func testACardLeavingOnItsOwnKeepsTheRoom() {
        var room = FloatingEndRoom()
        room.measured(180)
        room.measured(0)
        XCTAssertEqual(room.points, 180, "the page got shorter when the card left, so every row on screen moved")
        XCTAssertEqual(room.current, 0)
    }

    func testAShorterCardKeepsTheTallestRoom() {
        var room = FloatingEndRoom()
        room.measured(240)
        room.measured(120)
        XCTAssertEqual(room.points, 240)
    }

    func testANewVisitStartsFromWhatFloatsThen() {
        var room = FloatingEndRoom()
        room.measured(240)
        room.measured(0)
        room.newVisit()
        XCTAssertEqual(room.points, 0)
        room.measured(90)
        room.newVisit()
        XCTAssertEqual(room.points, 90)
    }

    func testANonsenseMeasureLeavesNoRoom() {
        var room = FloatingEndRoom()
        room.measured(-20)
        XCTAssertEqual(room.points, 0)
        room.measured(.nan)
        XCTAssertEqual(room.points, 0)
        room.measured(.infinity)
        XCTAssertEqual(room.points, 0)
    }
}
