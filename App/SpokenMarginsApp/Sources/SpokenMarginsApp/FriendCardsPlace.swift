import SessionKit
import SwiftUI

/// Keeps the item screen on the friends' cards when one leaves (#6141): the cards say whether their top has scrolled
/// above the visible part of the page, and when the list changes the page asks `FriendCardLeaving` where to go.
///
/// A reference the views never observe: scrolling writes to it, and no write redraws the page.
@MainActor
final class FriendCardsPlace {
    /// The friends' section, whose top is its heading.
    static let headingID = "item.friendCards"
    /// The sections below the friends' cards, whose top is where the cards were once none are left.
    static let afterCardsID = "item.afterFriendCards"

    static func cardID(_ layerID: String) -> String { "item.friendCard.\(layerID)" }

    private var topPassed: Set<String> = []

    fileprivate func card(_ layerID: String, topPassed passed: Bool) {
        if passed { topPassed.insert(layerID) } else { topPassed.remove(layerID) }
    }

    /// Moves the page when a card the listener had scrolled into has left; otherwise leaves it where it is.
    func cardsChanged(from before: FriendCardLeaving.Cards, to after: FriendCardLeaving.Cards, page: ScrollViewProxy) {
        let target = FriendCardLeaving.target(from: before, to: after, topPassed: topPassed)
        topPassed.formIntersection(after.cardIds)
        switch target {
        case .card(let layerID): page.scrollTo(Self.cardID(layerID), anchor: .top)
        case .friendsHeading: page.scrollTo(Self.headingID, anchor: .top)
        case .whereCardsWere: page.scrollTo(Self.afterCardsID, anchor: .top)
        case nil: break
        }
    }
}

extension View {
    /// A friend's card on the item screen: the id the page scrolls to, and whether its top is above the visible part.
    /// Nothing elsewhere (`place` nil), such as the Timeline's list of friends' layers.
    @ViewBuilder
    func friendCardPlace(_ layerID: String, in place: FriendCardsPlace?) -> some View {
        if let place {
            id(FriendCardsPlace.cardID(layerID))
                // A Bool, so the action runs when the top crosses the edge, not on every frame of a scroll.
                .onGeometryChange(for: Bool.self) { $0.frame(in: .scrollView(axis: .vertical)).minY < 0 } action: { passed in
                    place.card(layerID, topPassed: passed)
                }
        } else {
            self
        }
    }
}
