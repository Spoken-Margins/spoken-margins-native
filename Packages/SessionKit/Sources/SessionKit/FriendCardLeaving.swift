import Foundation

/// Where the item screen goes when a friend's card leaves it (#6141). A scroll view keeps its offset when content above
/// the visible part shrinks, so a card the listener had scrolled into (Stop answers, the last "Hide this Margin", "Hide
/// this sender") left the screen on whatever came a card's height further down: at AX5, the Listening sessions, about
/// 1,000 points below the next friend's card.
///
/// A card whose top was still on screen needs nothing: the next card moves up into its place in view. A card whose top
/// had scrolled above the visible part hands the screen to the next card's top, to the friends' heading when no card
/// follows it, and to where the cards were when none are left.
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

    /// Nil when the page should stay where it is: another item, no card gone, or only cards whose tops were on screen.
    /// `topPassed` holds the cards whose top was above the visible part of the page when they left.
    public static func target(from before: Cards, to after: Cards, topPassed: Set<String>) -> Target? {
        guard before.itemId == after.itemId else { return nil }
        let remaining = Set(after.cardIds)
        // The lowest card that left with its top scrolled past: the screen was on it, or on something below it.
        guard let index = before.cardIds.lastIndex(where: { !remaining.contains($0) && topPassed.contains($0) }) else {
            return nil
        }
        if let next = before.cardIds[index...].first(where: remaining.contains) { return .card(next) }
        return after.cardIds.isEmpty ? .whereCardsWere : .friendsHeading
    }
}
