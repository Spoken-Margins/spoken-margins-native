import Foundation

/// When a card or line that arrives on its own may show on a screen (#6512). The owner's rule (2026-12-18): a control
/// never moves because something arrived on its own, and a card or line put above a list's rows moves every row under
/// it. So an arrival that can wait waits for the listener's next visit to the screen:
///
/// - present when the visit starts, or within `openingWindow` of it while the screen is still opening: it shows;
/// - arriving later in the visit: it is held, and shows on the next visit;
/// - leaving on its own while it shows: it leaves its room empty until the visit ends, when the caller asks for that
///   (a status line). A card the listener dismisses collapses at once: that move is theirs;
/// - coming back into the room it left in the same visit: it shows again, in its own room.
///
/// One ledger per screen visit, keyed by the arrival's name. The view asks it each time its body runs.
public struct ArrivalHoldLedger: Sendable, Equatable {
    /// How long after a visit starts the screen counts as still opening: an arrival in it is part of the screen loading.
    public static let openingWindow: TimeInterval = 0.4

    public enum Decision: Equatable, Sendable {
        /// Draw the content.
        case show
        /// Draw nothing, but keep the room it took (its last measured height).
        case keepRoom
        /// Draw nothing and take no room.
        case hide
    }

    private struct Entry: Equatable, Sendable {
        var shown = false
        var roomKept = false
        /// Seen absent this visit: only then is its coming an arrival. A row a list draws late (scrolled into view after
        /// the opening) with its line already there was there all along, so it shows.
        var seenAbsent = false
    }

    private var visitStart: Date?
    private var entries: [String: Entry] = [:]

    public init() {}

    /// A visit to the screen starts: every arrival is decided afresh.
    public mutating func begin(at now: Date) {
        visitStart = now
        entries = [:]
    }

    /// The listener left the screen: the next visit shows whatever is there by then.
    public mutating func end() {
        visitStart = nil
        entries = [:]
    }

    /// Whether `key` is drawn now. `keepsRoomWhenGone` keeps a line's room once it leaves on its own.
    ///
    /// With `holdsArrivals` false nothing waits: only the room rule applies. For a block a listener's own tap can bring
    /// in (the item screen's preparing line after Prepare), where waiting would leave the tap unanswered.
    public mutating func decide(_ key: String, isPresent: Bool, keepsRoomWhenGone: Bool = false, holdsArrivals: Bool = true,
                                at now: Date) -> Decision {
        // A body can run before the screen's own appearance is reported: that first look starts the visit.
        let start = visitStart ?? now
        if visitStart == nil { visitStart = now }
        let opening = now.timeIntervalSince(start) <= Self.openingWindow
        var entry = entries[key] ?? Entry()
        defer { entries[key] = entry }
        if opening {
            // Still opening: whatever is there is part of the screen loading.
            entry.shown = isPresent
            entry.roomKept = false
            if !isPresent { entry.seenAbsent = true }
            return isPresent ? .show : .hide
        }
        if isPresent {
            // Shown, back in the room it left, or never seen absent (its row only now drawn): draw it. Otherwise it
            // arrived on its own and waits for the next visit.
            if entry.shown || entry.roomKept || !entry.seenAbsent || !holdsArrivals {
                entry.shown = true
                entry.roomKept = false
                return .show
            }
            return .hide
        }
        entry.seenAbsent = true
        if entry.shown {
            // Left on its own while showing.
            entry.shown = false
            entry.roomKept = keepsRoomWhenGone
        }
        return entry.roomKept ? .keepRoom : .hide
    }
}
