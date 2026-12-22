import Foundation

/// What a pinned card's scroll shows past its edges (#5707). The card's words scroll inside the room above the dock once
/// its buttons and words don't both fit, and on an iPhone SE at xxxLarge that left only the tops of the detail line's
/// letters above "Skip to Ada now", with nothing to say more words were there (Test Desk on 2d259c93c, 2026-12-18). The
/// Design draws a scrolling card's words fading at the edge that has more, with a scroll bar. This says which edges have
/// more and how long the fade is; the app's `ScrollOverflowCue` draws it.
public struct ScrollOverflow: Equatable, Sendable {
    /// Words scrolled past the top.
    public var above: Bool
    /// Words still below the visible part.
    public var below: Bool
    /// The height of the visible part.
    public var visibleHeight: Double

    public static let none = ScrollOverflow(above: false, below: false, visibleHeight: 0)

    /// Less than half a point either way is rounding, not words.
    public static let tolerance: Double = 0.5

    public init(above: Bool, below: Bool, visibleHeight: Double) {
        self.above = above
        self.below = below
        self.visibleHeight = visibleHeight
    }

    /// From a scroll's geometry: the content's height and the visible rectangle in the content's own coordinates.
    public init(contentHeight: Double, visibleMinY: Double, visibleHeight: Double) {
        let visible = max(visibleHeight, 0)
        self.init(
            above: visibleMinY > Self.tolerance,
            below: contentHeight - (visibleMinY + visible) > Self.tolerance,
            visibleHeight: visible)
    }

    /// How tall each fade is: about one line of the card's smallest words, and never more than a quarter of the visible
    /// part, so two fades leave at least half of it at full strength.
    public func fadeLength(lineHeight: Double) -> Double {
        max(0, min(lineHeight, visibleHeight / 4))
    }
}
