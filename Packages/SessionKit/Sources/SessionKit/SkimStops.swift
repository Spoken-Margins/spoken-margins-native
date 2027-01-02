import Foundation

/// A place Skim can go: a chapter start or a Margin (#182, #458).
public struct SkimStop: Sendable, Equatable {
    public enum Kind: Int, Sendable, Equatable, Comparable {
        // A chapter sorts before a Margin at the same position.
        case chapter = 0
        case margin = 1

        public static func < (lhs: Kind, rhs: Kind) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public let kind: Kind
    public let id: String
    /// In the item's playback unit: milliseconds for media, characters for spoken text.
    public let position: Int
    /// A friend's Margin that is never spoken (`SharedMarginAudio.canOffer` is false): Skim goes to its place and
    /// plays on, with no lead-in and no voice, as it does for a chapter (#4934). Its `kind` stays `.margin`, so it still
    /// beats the scene summary in `SkimStopRouting.choose`.
    public let isSilent: Bool
    /// The listener's own written Margin (#4938): a silent stop too, with no lead-in and no voice. A landing on it gathers the
    /// own written stops just after it (`SilentMarginLanding.init(own:in:margins:itemId:)`), so a burst of notes takes one press.
    public let isOwnWritten: Bool

    /// Breaks a tie on position and kind: the id, or for a friend's Margin its packet's record order (#7242).
    let order: String

    public static func == (lhs: SkimStop, rhs: SkimStop) -> Bool {
        lhs.kind == rhs.kind && lhs.id == rhs.id && lhs.position == rhs.position && lhs.isSilent == rhs.isSilent
            && lhs.isOwnWritten == rhs.isOwnWritten
    }

    public init(kind: Kind, id: String, position: Int, isSilent: Bool = false, isOwnWritten: Bool = false, order: String? = nil) {
        self.order = order ?? id
        self.kind = kind
        self.id = id
        self.position = max(0, position)
        self.isSilent = isSilent
        self.isOwnWritten = isOwnWritten
    }

    public static func chapter(_ chapter: Chapter) -> SkimStop {
        SkimStop(kind: .chapter, id: chapter.id, position: chapter.startChar)
    }

    public static func chapter(_ chapter: MediaTimelineChapter) -> SkimStop {
        SkimStop(kind: .chapter, id: chapter.id, position: chapter.startMs)
    }

    /// The listener's own Margin, or nil when it has no position in `unit`. A moved Margin with no saved place has
    /// none: its zeros are not a stop (#4233).
    public static func margin(_ margin: Interjection, unit: SkimStops.PositionUnit) -> SkimStop? {
        guard margin.hasPlace else { return nil }
        let position: Int?
        switch unit {
        case .milliseconds: position = margin.anchor.mediaTimeMs
        case .characters: position = margin.anchor.startChar
        }
        guard let position, position >= 0 else { return nil }
        return SkimStop(kind: .margin, id: margin.id, position: position)
    }

    /// A shared Margin at its one place in the session (`SharedMarginSessionPlace`, #6459), or nil. `clock` is the
    /// session's: on an article's narration, a Margin matched in the listener's text is found on the narration's clock.
    /// Without one, milliseconds count a recording's own time and characters the text. A clock that doesn't count in
    /// `unit` places nothing.
    public static func margin(
        _ margin: ImportedCommentaryInterjection, unit: SkimStops.PositionUnit, clock: SharedMarginClock? = nil
    ) -> SkimStop? {
        let clock = clock ?? unit.restingSharedMarginClock
        guard clock.countsMilliseconds == unit.countsMilliseconds,
              let place = SharedMarginSessionPlace(margin, clock: clock), place.position >= 0 else { return nil }
        return SkimStop(kind: .margin, id: margin.id, position: place.position,
                        order: "imported-" + SharedMarginPacketOrder.tieKey(margin))
    }

    /// The listener's own written Margin, at the same place `margin(_:unit:)` gives it, as a silent stop, or nil with none (#4938).
    /// Whether the Margin should be a stop at all is `SilentMarginWords.ownWrittenGoesTo`, which `SkimStopRouting.stops` asks.
    public static func silentMargin(_ margin: Interjection, unit: SkimStops.PositionUnit) -> SkimStop? {
        Self.margin(margin, unit: unit).map {
            SkimStop(kind: .margin, id: $0.id, position: $0.position, isSilent: true, isOwnWritten: true)
        }
    }

    /// A friend's Margin that is never spoken, at the same place `margin(_:unit:clock:)` gives it, or nil with none (#4934).
    public static func silentMargin(
        _ margin: ImportedCommentaryInterjection, unit: SkimStops.PositionUnit, clock: SharedMarginClock? = nil
    ) -> SkimStop? {
        Self.margin(margin, unit: unit, clock: clock).map {
            SkimStop(kind: .margin, id: $0.id, position: $0.position, isSilent: true, order: $0.order)
        }
    }
}

/// Where Skim goes next or back to, and where a Margin's lead-in starts (#458).
///
/// One answer for the Skim control, its label and the playback bar. Pure: the app passes the
/// playhead and, after a Skim, the stop it went to.
public struct SkimStops: Sendable, Equatable {
    public static let minimumLeadInMs = 30_000
    public static let maximumLeadInMs = 120_000

    public enum PositionUnit: Sendable, Equatable {
        case milliseconds
        /// Spoken text, where positions are characters; converts the lead-in's length.
        case characters(perSecond: Double)

        var countsMilliseconds: Bool {
            if case .milliseconds = self { return true }
            return false
        }

        /// The clock a friend's Margin is placed on when the caller names none: a recording's own time, or the text.
        var restingSharedMarginClock: SharedMarginClock { countsMilliseconds ? .media : .text }

        /// `ms` of source time in this unit, with no clamp: the same conversion as `SkimStops.leadInLength(ms:)`
        /// without its 30 s to 2 min limits, for a window shorter than a lead-in (#4934).
        public func positions(forMs ms: Int) -> Int {
            switch self {
            case .milliseconds: return ms
            case .characters(let perSecond):
                let rate = perSecond.isFinite ? min(max(0, perSecond), 1_000_000) : 0
                return Int((Double(ms) / 1_000 * rate).rounded())
            }
        }
    }

    public enum LeadInClamp: Sendable, Equatable {
        case itemStart
        case previousStop(SkimStop)
    }

    public struct Target: Sendable, Equatable {
        public let stop: SkimStop
        /// Where a Margin's lead-in starts. Nil for a chapter, or for a second press during the
        /// lead-in, which goes straight to the Margin.
        public let leadInStart: Int?
        /// Set when the full lead-in didn't fit before the item's start or the previous stop.
        public let leadInClamp: LeadInClamp?

        /// Where playback should start.
        public var startPosition: Int { leadInStart ?? stop.position }
        public var isLeadInClamped: Bool { leadInClamp != nil }
    }

    /// In playback order: position, then chapter before Margin, then id.
    public let stops: [SkimStop]
    public let unit: PositionUnit
    /// The item has stops a listener's AI or a friend marked as the good parts (#5475, Design Default 7): Skim goes stop
    /// to stop and leaves chapters out in a direction that has any Margin stop left, falling back to chapters past the
    /// last one.
    public let prefersMarginStops: Bool

    public init(chapters: [SkimStop], margins: [SkimStop], unit: PositionUnit = .milliseconds, prefersMarginStops: Bool = false) {
        self.unit = unit
        self.prefersMarginStops = prefersMarginStops
        let sorted = (chapters + margins).sorted { lhs, rhs in
            if lhs.position != rhs.position { return lhs.position < rhs.position }
            if lhs.kind != rhs.kind { return lhs.kind < rhs.kind }
            return lhs.order < rhs.order
        }
        // A stop listed twice (the same chapter, or one Margin passed as own and shared) is visited
        // once, at its earliest position; a repeat would make "next" return it forever.
        var seen = Set<String>()
        stops = sorted.filter { seen.insert("\($0.kind.rawValue):\($0.id)").inserted }
    }

    /// The next stop after the playhead. A stop at the playhead itself is not next, unless it
    /// comes after `current` (the stop the last Skim went to) at the same position.
    public func next(playhead: Int, current: SkimStop? = nil, leadInMs: Int = minimumLeadInMs) -> Target? {
        if let marginsOnly, let target = marginsOnly.next(playhead: playhead, current: current, leadInMs: leadInMs) { return target }
        let index: Int?
        if let currentIndex = anchoredIndex(of: current, playhead: playhead, leadInMs: leadInMs, untilNextPosition: true) {
            if playhead < stops[currentIndex].position {
                // A second press during the lead-in goes straight to the Margin.
                return Target(stop: stops[currentIndex], leadInStart: nil, leadInClamp: nil)
            }
            index = currentIndex + 1
        } else {
            index = stops.firstIndex { $0.position > playhead }
        }
        guard let index, stops.indices.contains(index) else { return nil }
        return target(at: index, leadInMs: leadInMs)
    }

    /// The last stop before the playhead, or before `current` when the playhead is at it or in its lead-in.
    public func previous(playhead: Int, current: SkimStop? = nil, leadInMs: Int = minimumLeadInMs) -> Target? {
        if let marginsOnly, let target = marginsOnly.previous(playhead: playhead, current: current, leadInMs: leadInMs) { return target }
        let index: Int?
        if let currentIndex = anchoredIndex(of: current, playhead: playhead, leadInMs: leadInMs, untilNextPosition: false) {
            index = currentIndex - 1
        } else {
            index = stops.lastIndex { $0.position < playhead }
        }
        guard let index, stops.indices.contains(index) else { return nil }
        return target(at: index, leadInMs: leadInMs)
    }

    /// Lead-in length in the item's unit, after clamping the requested time to 30 s through 2 min.
    public func leadInLength(ms: Int) -> Int {
        unit.positions(forMs: min(max(ms, Self.minimumLeadInMs), Self.maximumLeadInMs))
    }

    // MARK: Private

    /// The same list without its chapters, when `prefersMarginStops` is set and there is a Margin stop at all.
    private var marginsOnly: SkimStops? {
        guard prefersMarginStops else { return nil }
        let margins = stops.filter { $0.kind == .margin }
        guard !margins.isEmpty else { return nil }
        return SkimStops(chapters: [], margins: margins, unit: unit)
    }

    /// `current`'s index when the playhead is in its lead-in or at it, else nil. Going forward it
    /// stays current while playback continues past it, until the next position with a stop, so a
    /// stop sharing its position is still visited.
    private func anchoredIndex(of current: SkimStop?, playhead: Int, leadInMs: Int, untilNextPosition: Bool) -> Int? {
        guard let current, let index = stops.firstIndex(of: current) else { return nil }
        guard playhead >= target(at: index, leadInMs: leadInMs).startPosition else { return nil }
        guard untilNextPosition else { return playhead <= current.position ? index : nil }
        guard let following = stops[index...].first(where: { $0.position > current.position }) else { return index }
        return playhead < following.position ? index : nil
    }

    /// The furthest back a lead-in for `stops[index]` may start: the previous stop, else the item's start.
    private func lowerBound(before index: Int) -> (position: Int, clamp: LeadInClamp) {
        index > 0 ? (stops[index - 1].position, .previousStop(stops[index - 1])) : (0, .itemStart)
    }

    private func target(at index: Int, leadInMs: Int) -> Target {
        let stop = stops[index]
        // A chapter, or a Margin that is never spoken, has no lead-in: there is no voice for it to lead into (#4934).
        guard stop.kind == .margin, !stop.isSilent else { return Target(stop: stop, leadInStart: nil, leadInClamp: nil) }
        let wanted = stop.position - leadInLength(ms: leadInMs)
        let bound = lowerBound(before: index)
        let start = max(wanted, bound.position)
        return Target(stop: stop, leadInStart: start, leadInClamp: wanted < bound.position ? bound.clamp : nil)
    }
}
