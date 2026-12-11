import XCTest
@testable import SessionKit

/// #6141: where the item screen goes when a friend's card leaves it.
final class FriendCardLeavingTests: XCTestCase {
    private func cards(_ ids: [String], item: String = "item") -> FriendCardLeaving.Cards {
        .init(itemId: item, cardIds: ids)
    }

    /// The screen on these cards (top above it, the rest in it); any other card's top shown.
    private func holding(_ ids: [String]) -> [String: FriendCardLeaving.Position] {
        Dictionary(uniqueKeysWithValues: ids.map { ($0, .holdsScreen) })
    }

    /// The report's case: scrolled into Ana's card, it goes, and the screen lands on Ben's.
    func testACardScrolledIntoHandsTheScreenToTheNextCard() {
        let target = FriendCardLeaving.target(from: cards(["ana", "ben"]), to: cards(["ben"]), positions: holding(["ana"]))
        XCTAssertEqual(target, .card("ben"))
    }

    /// The next card moves up into the place of one whose top was on screen, so the page stays put; a card above the
    /// one that left holding the screen is not the one that left.
    func testACardTheScreenWasNotOnMovesNothing() {
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ana", "ben"]), to: cards(["ben"]), positions: holding([])))
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ana", "ben"]), to: cards(["ana"]), positions: holding(["ana"])))
    }

    func testTheLastCardInTheListHandsTheScreenToTheFriendsHeading() {
        let target = FriendCardLeaving.target(from: cards(["ana", "ben"]), to: cards(["ana"]), positions: holding(["ben"]))
        XCTAssertEqual(target, .friendsHeading)
    }

    func testTheOnlyCardLeavesTheScreenWhereTheCardsWere() {
        XCTAssertEqual(FriendCardLeaving.target(from: cards(["ana"]), to: cards([]), positions: holding(["ana"])), .whereCardsWere)
    }

    /// One sender's two cards go together ("Hide this sender"): the screen goes past both to the next card left.
    func testSeveralCardsGoneSkipToTheFirstOneLeftBelow() {
        let target = FriendCardLeaving.target(
            from: cards(["ana-1", "ana-2", "ben"]), to: cards(["ben"]), positions: holding(["ana-1"]))
        XCTAssertEqual(target, .card("ben"))
        let between = FriendCardLeaving.target(
            from: cards(["ana-1", "cy", "ana-2", "ben"]), to: cards(["cy", "ben"]), positions: holding(["ana-1"]))
        XCTAssertEqual(between, .card("cy"), "the card right after the one the screen was on")
    }

    /// A sender who resent has a card above the screen as well as one below it; "Hide this sender" takes both, and the
    /// page loses the height of the one above. The screen goes back to the card it was on.
    func testACardGoneFromAboveTheScreenKeepsTheScreenOnItsCard() {
        let positions: [String: FriendCardLeaving.Position] = ["sam-1": .above, "ben": .holdsScreen, "sam-2": .topShown]
        let target = FriendCardLeaving.target(from: cards(["sam-1", "ben", "sam-2"]), to: cards(["ben"]), positions: positions)
        XCTAssertEqual(target, .card("ben"))
        let benTopShown: [String: FriendCardLeaving.Position] = ["sam-1": .above, "ben": .topShown]
        XCTAssertEqual(FriendCardLeaving.target(from: cards(["sam-1", "ben"]), to: cards(["ben"]), positions: benTopShown), .card("ben"))
    }

    /// With the screen below every card (the Listening sessions), a card leaving above it does not pull the page up.
    func testTheScreenBelowEveryCardStaysPut() {
        let positions: [String: FriendCardLeaving.Position] = ["ana": .above, "ben": .above]
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ana", "ben"]), to: cards(["ben"]), positions: positions))
    }

    /// Opening another item replaces every card; that is not a card leaving.
    func testAnotherItemIsNotACardLeaving() {
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ana"], item: "a"), to: cards([], item: "b"), positions: holding(["ana"])))
    }

    /// A card arriving or coming back (Show again, #2846) moves nothing.
    func testACardArrivingMovesNothing() {
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ben"]), to: cards(["ana", "ben"]), positions: holding(["ben"])))
        XCTAssertNil(FriendCardLeaving.target(from: cards(["ben"]), to: cards(["ben"]), positions: holding(["ben"])))
    }

    /// The edges, measured from the visible top: a top exactly at it is shown; a bottom exactly at it is above.
    func testPositionAgainstTheVisibleTop() {
        XCTAssertEqual(FriendCardLeaving.Position(top: 0, bottom: 800), .topShown)
        XCTAssertEqual(FriendCardLeaving.Position(top: 30, bottom: 800), .topShown)
        XCTAssertEqual(FriendCardLeaving.Position(top: -1, bottom: 800), .holdsScreen)
        XCTAssertEqual(FriendCardLeaving.Position(top: -900, bottom: 1), .holdsScreen)
        XCTAssertEqual(FriendCardLeaving.Position(top: -900, bottom: 0), .above)
    }
}
