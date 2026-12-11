import SessionKit
import SwiftUI

/// Keeps the item screen on the friends' cards when one leaves (#6141): the cards report where they sit against the
/// visible part of the page, and when the list changes the page asks `FriendCardLeaving` where to go.
///
/// A reference the views never observe: scrolling writes to it, and no write redraws the page.
@MainActor
final class FriendCardsPlace {
    /// The friends' section, whose top is its heading.
    static let headingID = "item.friendCards"
    /// The sections below the friends' cards, whose top is where the cards were once none are left.
    static let afterCardsID = "item.afterFriendCards"

    static func cardID(_ layerID: String) -> String { "item.friendCard.\(layerID)" }

    /// A card's top and bottom in the scroll view's space, in whole points. That space starts at the top of the visible
    /// part, under the navigation bar: measured against the bar's 116 pt inset instead, a card 30 pt on screen counted as
    /// scrolled past (#6141, T3).
    fileprivate struct Edges: Equatable {
        let top: Int
        let bottom: Int
    }

    private var edges: [String: Edges] = [:]

    fileprivate func card(_ layerID: String, at edges: Edges) { self.edges[layerID] = edges }

    /// Moves the page when a card the screen was on has left; otherwise leaves it where it is.
    func cardsChanged(from before: FriendCardLeaving.Cards, to after: FriendCardLeaving.Cards, page: ScrollViewProxy) {
        let holding = Set(before.cardIds.filter { id in
            guard let card = edges[id] else { return false }
            return FriendCardLeaving.Position(top: Double(card.top), bottom: Double(card.bottom)) == .holdsScreen
        })
        let target = FriendCardLeaving.target(from: before, to: after, holdingScreen: holding)
        edges = edges.filter { after.cardIds.contains($0.key) }
        switch target {
        case .card(let layerID): page.scrollTo(Self.cardID(layerID), anchor: .top)
        case .friendsHeading: page.scrollTo(Self.headingID, anchor: .top)
        case .whereCardsWere: page.scrollTo(Self.afterCardsID, anchor: .top)
        case nil: break
        }
    }
}

extension View {
    /// A friend's card on the item screen: the id the page scrolls to, and where it sits against the visible part.
    /// Nothing elsewhere (`place` nil), such as the Timeline's list of friends' layers.
    @ViewBuilder
    func friendCardPlace(_ layerID: String, in place: FriendCardsPlace?) -> some View {
        if let place {
            id(FriendCardsPlace.cardID(layerID))
                // Whole points, and a write to an unobserved object: a scroll redraws nothing.
                .onGeometryChange(for: FriendCardsPlace.Edges.self) { proxy in
                    let frame = proxy.frame(in: .scrollView(axis: .vertical))
                    return .init(top: Int(frame.minY.rounded(.down)), bottom: Int(frame.maxY.rounded(.up)))
                } action: { edges in
                    place.card(layerID, at: edges)
                }
        } else {
            self
        }
    }
}
