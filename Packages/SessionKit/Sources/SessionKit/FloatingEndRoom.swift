import Foundation

/// The room at the end of a page for cards that float over its bottom (#6512): the Now page's friend's card, footnote
/// card, follow card and feedback tag, and the Library's copied-link offer. The room lets the last rows scroll clear of
/// a card that stays up a while.
///
/// It holds the tallest the floating cards have been during this visit and never shrinks while the visit lasts. Taken
/// live, a card leaving on its own (a friend's Margin ending, a note read where it is cited finishing, Paste's list read
/// out) made the page shorter by the card's height, and with the page scrolled to its end the scroll view pulled every
/// row on screen down under the listener's finger (audit on a3656c9). A new visit or a new item starts from what floats
/// then.
public struct FloatingEndRoom: Equatable, Sendable {
    /// The room to leave at the page's end, in points.
    public private(set) var points: Double = 0
    /// The floating cards' height as last measured.
    public private(set) var current: Double = 0

    public init() {}

    /// The floating cards measured `height` tall: the room grows to hold them and never shrinks during the visit.
    public mutating func measured(_ height: Double) {
        current = height.isFinite ? max(height, 0) : 0
        points = max(points, current)
    }

    /// A new visit to the page, or a new item on it: room for what floats now, and nothing more.
    public mutating func newVisit() {
        points = current
    }
}
