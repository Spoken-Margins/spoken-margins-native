import Foundation

/// What the quote link card says (#6376, Design "Screens", `docs/quote-links.md`): its eyebrow, the quote as shown, the
/// state line, the "more link notes" line and whether Keep shows. Pure; the app's `QuoteLinkCard` draws it.
public struct QuoteLinkCardState: Equatable, Sendable {
    public enum Finding: Equatable, Sendable {
        /// The phone is listening for the quote.
        case finding
        /// Heard: the cue is at the quote's real start.
        case found(startMs: Int)
        /// Not heard within the reach, ambiguous, Low Data Mode, Speech Recognition not allowed, or Play tapped first:
        /// the cue stays at the estimate. `listened` false: nothing was listened to (the link came in during a Margin
        /// recording or a live session), so the card says the plain "About here.", never that it couldn't hear the words.
        case aboutHere(atMs: Int, listened: Bool = true)
    }

    /// The Keep control in the card's top row.
    public enum Keep: Equatable, Sendable {
        /// While finding, and when the link has no notes to keep.
        case hidden
        case keep
        /// The notes from this same link are already on the episode: "Kept", inert.
        case kept
    }

    public static let findingWords = "Finding these words…"
    public static let aboutHereWords = "About here. I couldn't hear these words."
    /// A note-only link (no quote to listen for) at its `at`, or a quote nothing listened for.
    public static let aboutHereNoQuoteWords = "About here."

    public var by: String?
    /// The first stop's quote, nil for a note-only link or a quote outside 10 to 40 words.
    public var quote: String?
    /// The first stop's note.
    public var note: String?
    public var finding: Finding
    /// Stops 2 to 5: their place in ms when they have one (`at`), nil when not.
    public var moreStopTimesMs: [Int?]
    /// How many of the link's stops carry a note: what Keep stores.
    public var noteCount: Int
    public var isKept: Bool

    public init(link: QuoteLink, finding: Finding, isKept: Bool = false) {
        let first = link.stops.first
        by = link.by
        quote = first?.quote
        note = first?.note
        self.finding = finding
        moreStopTimesMs = link.stops.dropFirst().map(\.atMs)
        noteCount = link.stops.filter { $0.note != nil }.count
        self.isKept = isKept
    }

    /// Whether the phone should listen for the first stop's quote at all (Default taken 6: only a 10 to 40 word quote).
    public static func listensFor(_ link: QuoteLink) -> Bool { link.stops.first?.quote != nil }

    /// The card's state before any listening: finding when there is a quote to listen for, else where the link opens.
    public static func opening(_ link: QuoteLink, estimateMs: Int) -> Finding {
        if listensFor(link) { return .finding }
        if link.stops.first?.atMs == nil { return .found(startMs: 0) } // "Starts at 0:00"
        return .aboutHere(atMs: estimateMs)
    }

    /// "Says it's from Claude"; "From a link" without `by`. Anyone can write `by`, so the card never asserts it.
    public var eyebrow: String {
        guard let by, !by.isEmpty else { return "From a link" }
        return "Says it's from \(by)"
    }

    /// The quote in curly quotes, with any quote marks at its ends stripped first.
    public var shownQuote: String? {
        guard let quote else { return nil }
        let marks: Set<Character> = ["\"", "'", "“", "”", "‘", "’", "«", "»", "„"]
        var text = Substring(quote.trimmingCharacters(in: .whitespacesAndNewlines))
        while let first = text.first, marks.contains(first) { text = text.dropFirst() }
        while let last = text.last, marks.contains(last) { text = text.dropLast() }
        let inner = text.trimmingCharacters(in: .whitespaces)
        return inner.isEmpty ? nil : "“\(inner)”"
    }

    /// The state line.
    public var statusText: String {
        switch finding {
        case .finding: return Self.findingWords
        case .found(let startMs): return "Starts at \(Self.clock(startMs))"
        case .aboutHere: return triedToHear ? Self.aboutHereWords : Self.aboutHereNoQuoteWords
        }
    }

    /// Whether "couldn't hear these words" is true: there was a quote, and the phone listened for it.
    private var triedToHear: Bool {
        guard quote != nil else { return false }
        if case .aboutHere(_, let listened) = finding { return listened }
        return true
    }

    /// "2 more link notes · 31:05, 47:40"; "1 more link note · 31:05"; only the count when no stop has a place or when
    /// `compact` (the largest text sizes). Nil when the link has one stop.
    public func moreLine(compact: Bool = false) -> String? {
        let count = moreStopTimesMs.count
        guard count > 0 else { return nil }
        let head = count == 1 ? "1 more link note" : "\(count) more link notes"
        let times = moreStopTimesMs.compactMap { $0 }.map(Self.clock)
        guard !compact, !times.isEmpty else { return head }
        return "\(head) · \(times.joined(separator: ", "))"
    }

    public var keep: Keep {
        if isKept { return .kept }
        if finding == .finding || noteCount == 0 { return .hidden }
        return .keep
    }

    /// The banner after Keep: "3 link notes kept", "1 link note kept".
    public static func keptBanner(count: Int) -> String {
        count == 1 ? "1 link note kept" : "\(count) link notes kept"
    }

    /// VoiceOver's reading of the card: "Quote the link says is from Claude: <quote>. Starts at 24 minutes 52."
    public var accessibilityLabel: String {
        let source = (by?.isEmpty == false) ? "the link says is from \(by!)" : "from a link"
        var parts: [String] = []
        if let quote { parts.append("Quote \(source): \(quote).") } else { parts.append("Note \(source).") }
        switch finding {
        case .finding: parts.append("Finding these words.")
        case .found(let startMs): parts.append("Starts at \(Self.spokenClock(startMs)).")
        case .aboutHere: parts.append(triedToHear ? "About here. Couldn't hear these words." : "About here.")
        }
        return parts.joined(separator: " ")
    }

    /// "24:52", "1:02:03".
    public static func clock(_ ms: Int) -> String {
        let total = max(0, ms) / 1_000
        let hours = total / 3_600, minutes = (total % 3_600) / 60, seconds = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, seconds) }
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// "24 minutes 52", "1 hour 2 minutes 3".
    static func spokenClock(_ ms: Int) -> String {
        let total = max(0, ms) / 1_000
        let hours = total / 3_600, minutes = (total % 3_600) / 60, seconds = total % 60
        var words: [String] = []
        if hours > 0 { words.append(hours == 1 ? "1 hour" : "\(hours) hours") }
        words.append(minutes == 1 ? "1 minute" : "\(minutes) minutes")
        words.append("\(seconds)")
        return words.joined(separator: " ")
    }
}
