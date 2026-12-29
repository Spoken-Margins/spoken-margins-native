import Foundation

/// The first half second of a card that came up by itself (#7112): a finger already on its way down was aimed at what was
/// there before. A card that appears lets touches through to what it covers; a card whose buttons change in place takes the
/// touch and does nothing with it, so nothing behind it is hit. What the listener's own press brought up is live at once
/// (#460's double press). Touches only: VoiceOver, Switch Control and Voice Control act on the element, not the screen.
public struct ArrivalTapGuard: Equatable, Sendable {
    public enum Treatment: Equatable, Sendable {
        /// Taps work.
        case live
        /// The card takes no touches: they go to what is under it.
        case passesThrough
        /// The card takes touches and ignores them.
        case swallows
    }

    public static let interval: TimeInterval = 0.5
    /// How long after a listener's press a change on the card still counts as its answer: a voice has to load first.
    public static let ownPressWindow: TimeInterval = 1

    private var guarded: Treatment = .live
    private var until: TimeInterval = -.infinity
    private var lastPress: TimeInterval = -.infinity

    public init() {}

    /// The listener pressed a button on this card.
    public mutating func listenerPressed(at now: TimeInterval) { lastPress = now }

    /// The card appeared.
    public mutating func appeared(at now: TimeInterval) { start(.passesThrough, at: now) }

    /// The card's buttons changed in place.
    public mutating func changed(at now: TimeInterval) {
        // Still arriving: it goes on letting touches through, for a fresh half second.
        start(treatment(at: now) == .passesThrough ? .passesThrough : .swallows, at: now)
    }

    private mutating func start(_ treatment: Treatment, at now: TimeInterval) {
        guard now - lastPress > Self.ownPressWindow else { return }
        guarded = treatment
        until = now + Self.interval
    }

    public func treatment(at now: TimeInterval) -> Treatment { now < until ? guarded : .live }

    /// How long until taps work again.
    public func remaining(at now: TimeInterval) -> TimeInterval { max(0, until - now) }
}
