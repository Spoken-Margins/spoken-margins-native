import Foundation

/// Where the item screen goes when a friend's card leaves it (#6141). A scroll view keeps its offset when content above
/// the visible part shrinks, so a card the listener had scrolled into (Stop answers, the last "Hide this Margin", "Hide
/// this sender") left the screen on whatever came a card's height further down: at AX5, the Listening sessions, about
/// 1,000 points below the next friend's card.
///
/// Only a card the screen was on moves the page: its top above the visible part and its bottom still in it. It hands
/// the screen to the next card's top, to the friends' heading when no card follows it, and to where the cards were when
/// none are left. A card whose top was on screen needs nothing, since the next card moves up into its place in view, and
/// a card wholly above the screen leaves the page as it was.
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
    public enum Position: Equatable, Sendable {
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

    /// Nil when the page should stay where it is: another item, no card gone, or no card gone that the screen was on.
    /// `holdingScreen` holds the cards that were `.holdsScreen` when the list changed.
    public static func target(from before: Cards, to after: Cards, holdingScreen: Set<String>) -> Target? {
        guard before.itemId == after.itemId else { return nil }
        let remaining = Set(after.cardIds)
        guard let index = before.cardIds.firstIndex(where: { !remaining.contains($0) && holdingScreen.contains($0) }) else {
            return nil
        }
        if let next = before.cardIds[index...].first(where: remaining.contains) { return .card(next) }
        return after.cardIds.isEmpty ? .whereCardsWere : .friendsHeading
    }
}
