import Foundation

/// The room the Now page keeps for a friend's card (#7112): the item decides, not the card. An item with a friend's
/// Margin that can play keeps one fixed room at the top of Now from the moment it opens, so a card arriving, changing
/// or leaving moves nothing under it. Decided once per item load; after that only the listener changes it, by turning
/// Margins off or on for this listen. A friend's Margins that arrive while the item is open get no room until it is
/// opened again: their cards float.
public struct NowCardRoom: Equatable, Sendable {
    /// The item the room was decided for; nil until one has loaded.
    public private(set) var itemId: String?
    /// Whether that item had a friend's Margin that can play when it loaded.
    public private(set) var hasFriendsMargins = false
    /// Margins are on for this listen.
    public private(set) var marginsAreOn = true
    /// The listener folded the card (`folded`): only where the page can't show under an open one.
    public private(set) var isFolded = false

    public init() {}

    /// Whether the page keeps the room.
    public var isKept: Bool { hasFriendsMargins && marginsAreOn }

    /// The item on screen. A new item decides afresh; the same one again changes nothing, whatever its rows now hold.
    /// Returns whether this was a new load.
    @discardableResult
    public mutating func itemShown(id: String, hasFriendsMargins: Bool, marginsAreOn: Bool) -> Bool {
        guard !id.isEmpty, id != itemId else { return false }
        itemId = id
        self.hasFriendsMargins = hasFriendsMargins
        self.marginsAreOn = marginsAreOn
        isFolded = false
        return true
    }

    /// The listener turned Margins off or on for this listen.
    public mutating func marginsTurned(on: Bool) {
        marginsAreOn = on
        if !on { isFolded = false }
    }

    public mutating func folded(_ folded: Bool) { isFolded = folded && isKept }

    /// Whether the room is kept for `id`, before `itemShown` has been told of it too: the first frame then draws the
    /// room the item will have.
    public func isKept(for id: String, hasFriendsMargins: Bool, marginsAreOn: Bool) -> Bool {
        itemId == id ? isKept : hasFriendsMargins && marginsAreOn
    }

    // MARK: The countdown card the room is measured from

    /// The card whose height is the room: the countdown at its longest, one hour twelve minutes ahead, with this item's
    /// longest sender name and arrival line and its Skip button. Never drawn. Nil for an item with no named senders and
    /// no count, which still has a countdown: `names` may be empty.
    public static func measuringCard(
        names: [String?], count: Int, noun: SourceNoun, isMedia: Bool, arrivals: Set<Arrival>
    ) -> PinnedMarginCard {
        let name = names.compactMap { PinnedMarginCard.Subject.cleaned($0) }.max { ($0.count, $0) < ($1.count, $1) }
        let cards = arrivals.union([.playsByItself]).map { arrival in
            PinnedMarginCard(
                subject: .friend(name), stage: .upNext(msRemaining: measuringMs, arrival: arrival.stage),
                position: PinnedMarginCard.position(count, of: count), noun: noun,
                nextPress: isMedia ? .seekToLeadIn(mediaTimeMs: 0) : .playMarginNow)
        }
        // A tie keeps the same card every time.
        return cards.max { ($0.detail.count, $0.detail) < ($1.detail.count, $1.detail) }!
    }

    /// The ways a Margin of this item can arrive that hold for the whole listen: a Fresh layer waits, Autoplay on plays,
    /// off sounds a tone. Not the lines a Margin gets once it has been announced.
    public enum Arrival: CaseIterable, Hashable, Sendable {
        case playsByItself, toneThenTap, waitsForYou

        var stage: PinnedMarginCard.Arrival {
            switch self {
            case .playsByItself: .playsByItself
            case .toneThenTap: .toneThenTap
            case .waitsForYou: .waitsForYou
            }
        }
    }

    static let measuringMs = 72 * 60_000

    // MARK: Heights

    /// Above the card, under the pane's top.
    public static let gapAbove: Double = 4
    /// Under the countdown card, before the page's own top padding.
    public static let gapBelow: Double = 15
    /// What every drawn card keeps between its edge and the pill or band under it.
    public static let gapAbovePill: Double = 8

    /// The room for a card `card` tall, never past `roomAbovePill` (from the slot's top to the tallest pill the item can
    /// show).
    public static func height(card: Double, roomAbovePill: Double?) -> Double {
        let wanted = gapAbove + max(card, 0) + gapBelow
        guard let roomAbovePill else { return wanted }
        return min(wanted, max(roomAbovePill, 0))
    }

    /// Whether the page shows under an open card: one whole row fits between the open countdown card's room and the
    /// tallest pill. Where it doesn't, the page hides under an open card, the room is the folded card's, and the card
    /// offers to fold. True until both are measured.
    public static func pageShowsUnderCard(openRoom: Double, roomAbovePill: Double?) -> Bool {
        guard openRoom > 0, let roomAbovePill, roomAbovePill > 0 else { return true }
        return roomAbovePill - openRoom >= PlayerSplitLayout.pageRowUnderCard
    }

    /// The tallest a card's words and buttons may be so its drawn edge ends `gapAbovePill` above the pill it counts:
    /// `roomAbovePill` from the slot's top to that pill, less the gap above the card and its own `padding` top and bottom.
    /// No floor: a floor put the card over "1 note" and Next Margin on an iPhone SE at the largest text (#6798). The words
    /// scroll inside what is left.
    public static func cardContentCap(roomAbovePill: Double, padding: Double) -> Double {
        max(roomAbovePill - gapAbovePill - gapAbove - 2 * padding, 0)
    }
}
