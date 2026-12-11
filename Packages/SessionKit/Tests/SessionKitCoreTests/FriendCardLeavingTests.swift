import XCTest
@testable import SessionKit

/// #6141: where the item screen goes when a friend's card leaves it.
final class FriendCardLeavingTests: XCTestCase {
    private func cards(_ ids: [String], item: String = "item") -> FriendCardLeaving.Cards {
        .init(itemId: item, cardIds: ids)
    }

    /// The report's case: scrolled into Ana's card, it goes, and the screen lands on Ben's.
    func testACardScrolledIntoHandsTheScreenToTheNextCard() {
        let target = FriendCardLeaving.target(from: cards(["ana", "ben"]), to: cards(["ben"]), holdingScreen: ["ana"])
        XCTAssertEqual(target, .card("ben"))
    }

    /// The next card moves up into the place of one whose top was on screen, so the page stays put; a card above the
    /// one that left holding the screen is not the one that left.
    func testACardTheScreenWasNotOnMovesNothing() {
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ana", "ben"]), to: cards(["ben"]), holdingScreen: []))
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ana", "ben"]), to: cards(["ana"]), holdingScreen: ["ana"]))
    }

    func testTheLastCardInTheListHandsTheScreenToTheFriendsHeading() {
        let target = FriendCardLeaving.target(from: cards(["ana", "ben"]), to: cards(["ana"]), holdingScreen: ["ben"])
        XCTAssertEqual(target, .friendsHeading)
    }

    func testTheOnlyCardLeavesTheScreenWhereTheCardsWere() {
        XCTAssertEqual(FriendCardLeaving.target(from: cards(["ana"]), to: cards([]), holdingScreen: ["ana"]), .whereCardsWere)
    }

    /// One sender's two cards go together ("Hide this sender"): the screen goes past both to the next card left.
    func testSeveralCardsGoneSkipToTheFirstOneLeftBelow() {
        let target = FriendCardLeaving.target(
            from: cards(["ana-1", "ana-2", "ben"]), to: cards(["ben"]), holdingScreen: ["ana-1"])
        XCTAssertEqual(target, .card("ben"))
        let between = FriendCardLeaving.target(
            from: cards(["ana-1", "cy", "ana-2", "ben"]), to: cards(["cy", "ben"]), holdingScreen: ["ana-1"])
        XCTAssertEqual(between, .card("cy"), "the card right after the one the screen was on")
    }

    /// Opening another item replaces every card; that is not a card leaving.
    func testAnotherItemIsNotACardLeaving() {
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ana"], item: "a"), to: cards([], item: "b"), holdingScreen: ["ana"]))
    }

    /// A card arriving or coming back (Show again, #2846) moves nothing.
    func testACardArrivingMovesNothing() {
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ben"]), to: cards(["ana", "ben"]), holdingScreen: ["ben"]))
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ben"]), to: cards(["ben"]), holdingScreen: ["ben"]))
    }

    /// The edges: a top exactly at the visible top is shown; a bottom exactly at it is above.
    func testPositionAgainstTheVisibleTop() {
        XCTAssertEqual(FriendCardLeaving.Position(top: 100, bottom: 900, visibleTop: 100), .topShown)
        XCTAssertEqual(FriendCardLeaving.Position(top: 300, bottom: 900, visibleTop: 100), .topShown)
        XCTAssertEqual(FriendCardLeaving.Position(top: 99, bottom: 900, visibleTop: 100), .holdsScreen)
        XCTAssertEqual(FriendCardLeaving.Position(top: -800, bottom: 101, visibleTop: 100), .holdsScreen)
        XCTAssertEqual(FriendCardLeaving.Position(top: -800, bottom: 100, visibleTop: 100), .above)
    }
}
