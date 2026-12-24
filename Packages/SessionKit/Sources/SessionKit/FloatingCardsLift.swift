import Foundation

/// How far the cards that float over the Now pane's bottom (a friend's card, the footnote card, the follow card, the
/// feedback tag, #6512) sit above it: clear of what already stands there.
/// 1. Next Margin's lane, when the pill floats over the pane. The lane is kept while Back to playing stands in for the
///    pill, so the cards never drop as the pill steps aside.
/// 2. The bands along the pane's bottom: Back to playing (#5457) and the week's Keep and Next (#6353). With the lift
///    dropped to 0 while Back to playing showed, a footnote card on an article sat on the button (audit on 3a07e6b).
///
/// The bands' part is held while a card floats: following can resume on its own and take Back to playing away, and the
/// card's Listen and Dismiss must not slide down under the listener's finger then. It grows when a band comes, which
/// Back to playing does only once the listener scrolls. With no card up it follows the bands.
public struct FloatingCardsLift: Equatable, Sendable {
    /// The bands' height as last measured.
    private var bands: Double = 0
    /// Whether a card or the tag floats now.
    private var cardsFloat = false
    /// The bands' height the cards clear.
    public private(set) var heldBands: Double = 0

    public init() {}

    /// The bands at the pane's bottom measured `height` tall in all, 0 with none.
    public mutating func bandsMeasured(_ height: Double) {
        bands = height.isFinite ? max(height, 0) : 0
        settle()
    }

    /// The floating stack measured `height` tall, 0 with no card up.
    public mutating func cardsMeasured(_ height: Double) {
        cardsFloat = height > 0.5
        settle()
    }

    private mutating func settle() {
        heldBands = cardsFloat ? max(heldBands, bands) : bands
    }

    /// The lane the cards leave Next Margin where it floats over the pane. At accessibility sizes it is the room the pinned
    /// card leaves the pill (#6490): "A good part next" is two lines there, taller than the 60 pt the lists keep clear.
    public static func pillLane(isAccessibilitySize: Bool) -> Double {
        isAccessibilitySize ? max(NextMarginPillClearance.points, PlayerSplitLayout.pinnedCardPillRoom) : NextMarginPillClearance.points
    }

    /// The lift in points.
    /// - `pillLane` is Next Margin's lane, 0 when the pill has no place over the pane.
    /// - `paneRoom` is the pane's visible height, 0 before it is measured.
    /// - `cardFloor` is the least a card needs to keep its headline and buttons whole at the text size in use
    ///   (`PlayerSplitLayout.pinnedCardFloor(headlineLine:loudLine:quietLine:)`). In a window too short for the lift and that
    ///   floor, the card keeps the floor and covers part of the band or of Next Margin: every floating card can be put away,
    ///   while a card whose Dismiss is cut off could not be. Next Margin's lane gives way too: held at 60 pt in a 173 pt
    ///   pane at accessibility5, it cut Listen in half (the look on 53db996).
    public func points(pillLane: Double, paneRoom: Double, cardFloor: Double) -> Double {
        let wanted = max(pillLane, heldBands, 0)
        guard paneRoom > 0 else { return wanted }
        return min(wanted, max(paneRoom - max(cardFloor, 0), 0))
    }

    /// The tallest the cards may be, padding included, once the stack is lifted by `lift`: `slotCap` (their share of the
    /// pane), and no more than the room left over the lift and `others`, the follow card and the feedback tag in the same
    /// stack. The cards are told this height, so their words give way and Listen and Dismiss stay whole. Told only
    /// `slotCap`, a card filled the whole pane and the lifted stack cut off its bottom, Dismiss included, on an iPhone 17
    /// at accessibility3 with Back to playing up and at accessibility5 without it (the look on 53db996).
    ///
    /// Never under `cardFloor` while the pane has it: the follow card and the tag scroll away before a card's buttons go.
    public static func cardsCap(slotCap: Double, paneRoom: Double, lift: Double, others: Double, cardFloor: Double) -> Double {
        let slot = max(slotCap, 0)
        let room = paneRoom > 0 ? max(paneRoom - max(lift, 0), 0) : slot
        return max(min(slot, room - max(others, 0)), min(cardFloor, slot, room))
    }
}
