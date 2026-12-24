import Foundation

/// Where the item screen goes when a friend's card leaves it (#6141). A scroll view keeps its offset when content above
/// the visible part shrinks, so a card the listener had scrolled into (Stop answers, the last "Hide this Margin", "Hide
/// this sender") left the screen on whatever came a card's height further down: at AX5, the Listening sessions, about
/// 1,000 points below the next friend's card.
///
/// Only a card that leaves from the screen's top or above it moves the page: its top above the visible part. The screen
/// goes to the top of the card it was on, or of the next card left after it; to the friends' heading when no card
/// follows; and to where the cards were when none are left. A card whose top was on screen needs nothing, since the next
/// card moves up into its place in view. When the screen is below every card (the Listening sessions), the page stays
/// as it was rather than pulling the listener up to the cards.
public enum FriendCardLeaving {
    /// The friends' cards on one item, in the order the screen draws them.
    public struct Cards: Equatable, Sendable {
        public var itemId: String
        public var cardIds: [String]

        public init(itemId: String, cardIds: [String]) {
            self.itemId = itemId
            self.cardIds = cardIds
        }
    }

    public enum Target: Equatable, Sendable {
        /// The top of this card, the one after the card that left.
        case card(String)
        /// The top of the friends' cards: no card followed the one that left, but some remain above it.
        case friendsHeading
        /// Where the cards were: none are left.
        case whereCardsWere
    }

    /// Where a card sits against the visible part of the page, from its edges measured down from the visible top.
    public enum Position: Hashable, Sendable {
        /// Its top is on screen, or below it.
        case topShown
        /// Its top is above the visible part and the rest reaches into it: the screen is on this card.
        case holdsScreen
        /// Wholly above the visible part.
        case above

        public init(top: Double, bottom: Double) {
            if top >= 0 { self = .topShown } else if bottom > 0 { self = .holdsScreen } else { self = .above }
        }
    }

    /// Nil when the page should stay where it is: another item, no card gone, no card gone from the screen's top or above
    /// it, or the screen below every card. `positions` holds where each card sat when the list changed; a card with none
    /// (not drawn yet) neither moves the page nor holds the screen.
    public static func target(from before: Cards, to after: Cards, positions: [String: Position]) -> Target? {
        guard before.itemId == after.itemId else { return nil }
        let remaining = Set(after.cardIds)
        let movesPage = before.cardIds.contains { id in
            !remaining.contains(id) && (positions[id] == .holdsScreen || positions[id] == .above)
        }
        // The card the screen was on, or the first one below it: one wholly above can leave with it ("Hide this
        // sender" takes every card of a sender who resent), and the page then loses its height too.
        let shown: Set<Position> = [.holdsScreen, .topShown]
        guard movesPage, let onScreen = before.cardIds.firstIndex(where: { positions[$0].map(shown.contains) == true }) else {
            return nil
        }
        if let next = before.cardIds[onScreen...].first(where: remaining.contains) { return .card(next) }
        return after.cardIds.isEmpty ? .whereCardsWere : .friendsHeading
    }
}
