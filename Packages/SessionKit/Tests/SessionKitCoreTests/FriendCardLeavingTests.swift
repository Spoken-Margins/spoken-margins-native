import XCTest
@testable import SessionKit

/// #6141: where the item screen goes when a friend's card leaves it.
final class FriendCardLeavingTests: XCTestCase {
    private func cards(_ ids: [String], item: String = "item") -> FriendCardLeaving.Cards {
        .init(itemId: item, cardIds: ids)
    }

    /// The report's case: scrolled into Ana's card, it goes, and the screen lands on Ben's.
    func testACardScrolledIntoHandsTheScreenToTheNextCard() {
        let target = FriendCardLeaving.target(from: cards(["ana", "ben"]), to: cards(["ben"]), topPassed: ["ana"])
        XCTAssertEqual(target, .card("ben"))
    }

    /// The next card moves up into the place of one whose top was on screen, so the page stays put.
    func testACardWhoseTopWasOnScreenMovesNothing() {
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ana", "ben"]), to: cards(["ben"]), topPassed: []))
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ana", "ben"]), to: cards(["ben"]), topPassed: ["ben"]),
                     "a card above the one that left had scrolled past, not the one that left")
    }

    func testTheLastCardInTheListHandsTheScreenToTheFriendsHeading() {
        let target = FriendCardLeaving.target(from: cards(["ana", "ben"]), to: cards(["ana"]), topPassed: ["ana", "ben"])
        XCTAssertEqual(target, .friendsHeading)
    }

    func testTheOnlyCardLeavesTheScreenWhereTheCardsWere() {
        XCTAssertEqual(FriendCardLeaving.target(from: cards(["ana"]), to: cards([]), topPassed: ["ana"]), .whereCardsWere)
    }

    /// One sender's two cards go together ("Hide this sender"): the screen goes past both to the next card left.
    func testSeveralCardsGoneSkipToTheFirstOneLeftBelow() {
        let target = FriendCardLeaving.target(
            from: cards(["ana-1", "ana-2", "ben"]), to: cards(["ben"]), topPassed: ["ana-1"])
        XCTAssertEqual(target, .card("ben"))
        let lower = FriendCardLeaving.target(
            from: cards(["ana-1", "cy", "ana-2", "ben"]), to: cards(["cy", "ben"]), topPassed: ["ana-1", "cy", "ana-2"])
        XCTAssertEqual(lower, .card("ben"), "the lowest card that went with its top passed is the one the screen was on")
    }

    /// Opening another item replaces every card; that is not a card leaving.
    func testAnotherItemIsNotACardLeaving() {
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ana"], item: "a"), to: cards([], item: "b"), topPassed: ["ana"]))
    }

    /// A card arriving or coming back (Show again, #2846) moves nothing.
    func testACardArrivingMovesNothing() {
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ben"]), to: cards(["ana", "ben"]), topPassed: ["ben"]))
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ben"]), to: cards(["ben"]), topPassed: ["ben"]))
    }
}
