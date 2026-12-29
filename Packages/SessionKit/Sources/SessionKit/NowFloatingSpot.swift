import Foundation

/// Which card floats above Next Margin's place on Now (#7112), one at a time: the slot's cards in `NowPinnedSlot`'s order,
/// then the follow offer, then the first-Margin prompt, then the one-other-way tip.
public struct NowCardQueue: Equatable, Sendable {
    /// What a card already holding the place means for the follow offer: the last-Margin card has no buttons and gives way.
    public enum Holder: Equatable, Sendable { case none, lastMargin, other }

    public var marginCard: Holder
    public var footnoteCardShowing: Bool
    public var draftChangesCardShowing: Bool
    public var speechAskShowing: Bool
    public var followOfferShowing: Bool
    public var firstMarginPromptShowing: Bool
    public var recordingIsLocked: Bool

    public init(marginCard: Holder = .none, footnoteCardShowing: Bool = false, draftChangesCardShowing: Bool = false,
                speechAskShowing: Bool = false, followOfferShowing: Bool = false, firstMarginPromptShowing: Bool = false,
                recordingIsLocked: Bool = false) {
        self.marginCard = marginCard
        self.footnoteCardShowing = footnoteCardShowing
        self.draftChangesCardShowing = draftChangesCardShowing
        self.speechAskShowing = speechAskShowing
        self.followOfferShowing = followOfferShowing
        self.firstMarginPromptShowing = firstMarginPromptShowing
        self.recordingIsLocked = recordingIsLocked
    }

    private var slotCardShowing: Bool { footnoteCardShowing || draftChangesCardShowing || speechAskShowing }

    /// Whether the follow offer may be asked for and drawn. Asking spends it, so it is asked only when its place is free.
    public var isFreeForFollow: Bool { marginCard != .other && !slotCardShowing && !recordingIsLocked }

    /// The follow offer takes the last-Margin card's place while it is up.
    public var followReplacesLastMargin: Bool { marginCard == .lastMargin && followOfferShowing && isFreeForFollow }

    public var isFreeForFirstMarginPrompt: Bool {
        marginCard == .none && !slotCardShowing && !followOfferShowing && !recordingIsLocked
    }

    /// Whether any floating card is up or due, so the way tip waits and isn't spent.
    public var isFreeForWayTip: Bool { isFreeForFirstMarginPrompt && !firstMarginPromptShowing }
}

/// The two things that can stand above Next Margin's place at once, a card and the feedback tag (#7112). Whichever came
/// first keeps the lower place; the other goes above it, and stays where it is when the lower one leaves.
public struct FloatingSpotStack: Equatable, Sendable {
    public enum Occupant: Equatable, Sendable { case card, tag }

    /// Who has the lower place, or had it while the one above it is still up.
    public private(set) var lower: Occupant?
    private var cardIsUp = false
    private var tagIsUp = false

    public init() {}

    public mutating func update(card: Bool, tag: Bool) {
        if !card && !tag {
            lower = nil
        } else if let holder = lower {
            // The lower one left and only it was there, or it is back in its own place: nothing to do. One that never had
            // company and is replaced hands the place over.
            let holderWasUp = holder == .card ? cardIsUp : tagIsUp
            let otherWasUp = holder == .card ? tagIsUp : cardIsUp
            let holderIsUp = holder == .card ? card : tag
            if holderWasUp, !otherWasUp, !holderIsUp { lower = holder == .card ? .tag : .card }
        } else {
            lower = card ? .card : .tag
        }
        cardIsUp = card
        tagIsUp = tag
    }

    /// Whether the lower place is empty but kept, so what stands above it doesn't drop.
    public var keepsLowerRoom: Bool {
        switch lower {
        case .card: !cardIsUp && tagIsUp
        case .tag: !tagIsUp && cardIsUp
        case nil: false
        }
    }
}
