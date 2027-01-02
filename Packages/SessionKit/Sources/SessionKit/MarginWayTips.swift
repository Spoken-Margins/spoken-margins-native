import Foundation

/// #6809: after a Margin is saved, one dismissible tip names one other way to make one. These are the rules: which tip,
/// how often, and when one is retired. Siri has no tip: its phrases are not yet shown working on a phone (#4814).
/// Picture and Mark exist only in a live session, so the "Ways to add a Margin" page teaches them, not a tip.
public enum MarginWayTip: String, CaseIterable, Sendable {
    /// In the order they are offered.
    case write, lockScreen, headphones, backTap, watch
    /// Not a way: this Margin has pauses a share can take out (#7152). Never picked by `next`; see `offersPauses`.
    case hearPauses

    public var words: String {
        switch self {
        case .write: "Can't talk? Write it."
        case .lockScreen: "Locked? The mic is on your Lock Screen."
        case .headphones: "Headphones: a double-press can add one."
        case .backTap: "A tap on the back of your phone can record."
        case .watch: "Record from your Watch."
        case .hearPauses: "Thinking out loud is fine."
        }
    }

    /// The card's link: a tip that needs a setting or a shortcut first says so.
    public var actionTitle: String {
        switch self {
        case .headphones, .backTap: "Set it up"
        case .write, .lockScreen, .watch: "All the ways"
        case .hearPauses: "Hear this without the pauses"
        }
    }

    /// The way a compact-control start shows the listener already knows, from the command's origin.
    public static func used(byCompactStartFrom origin: String) -> MarginWayTip? {
        if origin.hasSuffix(HeadphoneRemoteSignal.nextTrackOriginSuffix) { return .headphones }
        if origin == "compact_url" || origin == "locked_margin_intent" { return .lockScreen }
        return nil
    }
}

/// What this phone and listener can use right now.
public struct MarginWayTipContext: Equatable, Sendable {
    public var liveActivitiesOn: Bool
    public var doublePressStillSkips: Bool
    public var isPhone: Bool
    public var watchAppReady: Bool

    public init(liveActivitiesOn: Bool, doublePressStillSkips: Bool, isPhone: Bool, watchAppReady: Bool) {
        self.liveActivitiesOn = liveActivitiesOn
        self.doublePressStillSkips = doublePressStillSkips
        self.isPhone = isPhone
        self.watchAppReady = watchAppReady
    }

    func offers(_ tip: MarginWayTip) -> Bool {
        switch tip {
        case .write: true
        case .lockScreen: liveActivitiesOn
        case .headphones: doublePressStillSkips
        case .backTap: isPhone
        case .watch: watchAppReady
        case .hearPauses: false
        }
    }
}

/// What is remembered between launches. A tip is retired by its ✕, its link, the listener using that way, or three
/// showings; at most one tip is new on a calendar day.
public struct MarginWayTipHistory: Codable, Equatable, Sendable {
    public static let maximumShowings = 3

    public private(set) var retired: Set<String> = []
    public private(set) var showings: [String: Int] = [:]
    public private(set) var lastShownDay: String?

    public init() {}

    public func isRetired(_ tip: MarginWayTip) -> Bool {
        retired.contains(tip.rawValue) || showings[tip.rawValue, default: 0] >= Self.maximumShowings
    }

    /// The tip to show for a save made on `day`, or nil. Among those left, the least shown goes first, so an ignored
    /// tip gives the next one its turn.
    public func next(in context: MarginWayTipContext, day: String) -> MarginWayTip? {
        guard lastShownDay != day else { return nil }
        return MarginWayTip.allCases
            .filter { !isRetired($0) && context.offers($0) }
            .min { showings[$0.rawValue, default: 0] < showings[$1.rawValue, default: 0] }
    }

    /// Whether the card may offer to play a just-saved Margin without its pauses (#7152). It is about that Margin, so it
    /// may follow the first one and doesn't wait for another day; it still counts as the day's tip. Never once the
    /// first-share question is answered: this card asks the same thing.
    public func offersPauses(_ comparison: MarginPauseComparison, hasAnsweredShareQuestion: Bool) -> Bool {
        comparison.isWorthOffering && !hasAnsweredShareQuestion && !isRetired(.hearPauses)
    }

    public mutating func shown(_ tip: MarginWayTip, day: String) {
        showings[tip.rawValue, default: 0] += 1
        lastShownDay = day
    }

    public mutating func retire(_ tip: MarginWayTip) {
        retired.insert(tip.rawValue)
    }
}
