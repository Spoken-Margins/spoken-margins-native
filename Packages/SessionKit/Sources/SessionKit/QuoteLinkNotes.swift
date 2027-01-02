import Foundation

/// A quote link's notes as the player shows them (#6376, Design "Screens"; #6505 item 5): hollow evergreen diamonds on
/// the bar, "Link note" rows in the Margins tab and Nearby Margins, and the silent-stop card when the playhead reaches
/// one. The same notes before Keep (from the card's link, for this listen only) and after Keep (from the kept stop layer,
/// `QuoteLinkStops`). A link note is never read in a voice and never a friend's: it is drawn and listed apart from
/// Margins, in a shape and colour no Margin uses. Pure; the app only draws what this returns.
public enum QuoteLinkNotes {
    /// What a row, the card and VoiceOver call one note. The name `by` gives appears only in the arrival card's eyebrow.
    public static let name = "Link note"
    /// How many of the quote's words a row shows under the note.
    public static let openingWords = 8

    public struct Note: Equatable, Sendable, Identifiable {
        public let id: String
        /// The stop's number in the link (1 to 5).
        public let number: Int
        /// The AI's note, nil when the stop has none.
        public let note: String?
        /// The stop's quote, nil when it has none.
        public let quote: String?
        /// Where it sits in the listener's copy; nil when it has no place.
        public let timeMs: Int?
        /// True when the phone heard the quote there; false for a guess (`at`, an estimate).
        public let heard: Bool
        /// The first stop of a link whose card is up: its diamond sits above the thumb at the cue, and reaching it while
        /// playing raises no card (the arrival card already shows it).
        public let isCue: Bool
        /// Listed as a "Link note" row. False for a cue with no note, and for a card whose notes are already kept (the
        /// kept layer lists them).
        public let isListed: Bool

        public init(
            id: String, number: Int, note: String?, quote: String?, timeMs: Int?, heard: Bool, isCue: Bool = false,
            isListed: Bool = true
        ) {
            self.id = id
            self.number = number
            self.note = note
            self.quote = quote
            self.timeMs = timeMs
            self.heard = heard
            self.isCue = isCue
            self.isListed = isListed
        }

        /// "Link note · about 31:05".
        public var eyebrow: String { QuoteLinkNotes.eyebrow(timeMs: timeMs, heard: heard) }
        /// The quote's first words, in curly quotes: "“We started out with a very …”".
        public var quoteOpening: String? { QuoteLinkNotes.opening(of: quote) }
        /// "Link note, about 31 minutes".
        public var accessibilityLabel: String { QuoteLinkNotes.accessibilityLabel(timeMs: timeMs) }
        /// What a row says: the note, else the quote's opening (a stop with no note).
        public var rowWords: String { note ?? quoteOpening ?? QuoteLinkNotes.name }
    }

    /// The note a "Link note" button asks the Margins tab for (#6962): its id and time.
    public struct Requested: Equatable, Sendable {
        public let id: String
        public let atMs: Int?

        public init(id: String, atMs: Int?) {
            self.id = id
            self.atMs = atMs
        }
    }

    /// Where the Margins tab goes for a link-note request (#7101).
    public struct ScrollTarget: Equatable, Sendable {
        /// The list's id to scroll to: an arriving note's, or the thread holding a kept one.
        public let scrollID: String
        /// The asked note's own row, which opens whole and is washed; nil when no note was asked for by name.
        public let rowID: String?

        public init(scrollID: String, rowID: String? = nil) {
            self.scrollID = scrollID
            self.rowID = rowID
        }
    }

    /// Where the Margins tab scrolls for a link-note request. A requested note: itself while it is still arriving, else
    /// its kept row, else (Keep gave it a new id) the kept link note with the same stop number within
    /// `QuoteHeardMatch.samePlaceMs` of its time, or with either time missing, the one from the newest kept link
    /// (`linkLayers`, newest first). A requested note that is gone is never swapped for another: nil.
    /// Without one, for the card's "More" line with no other note (#6505): the first of the card's notes after the cue,
    /// else its first note, else the first kept link note's thread.
    public static func scrollTarget(
        arriving: [Note], threads: [MarginsTabList.Thread], requested: Requested? = nil, linkLayers: [String] = []
    ) -> ScrollTarget? {
        guard let requested else {
            if let note = arriving.first(where: { !$0.isCue }) ?? arriving.first { return ScrollTarget(scrollID: note.id) }
            return threads.first { $0.root.row.isLinkNote }.map { ScrollTarget(scrollID: $0.id) }
        }
        if arriving.contains(where: { $0.id == requested.id }) {
            return ScrollTarget(scrollID: requested.id, rowID: requested.id)
        }
        let rows = threads.flatMap { thread in thread.entries.map { (thread: thread.id, row: $0.row) } }
        if let own = rows.first(where: { $0.row.id == "imported-\(requested.id)" }) {
            return ScrollTarget(scrollID: own.thread, rowID: own.row.id)
        }
        // Only an id from before Keep can have become another: a kept id that is gone was removed.
        guard isArrivingId(requested.id), let number = stopNumber(of: requested.id) else { return nil }
        func age(_ row: MarginsControlCenter.Row) -> Int {
            linkLayers.firstIndex { row.id.hasPrefix("imported-\($0):") } ?? linkLayers.count
        }
        let same = rows.filter { entry in
            guard entry.row.isLinkNote, stopNumber(of: entry.row.id) == number else { return false }
            guard let asked = requested.atMs, let time = entry.row.timeMs else { return true }
            return abs(time - asked) < QuoteHeardMatch.samePlaceMs
        }
        return same.min { age($0.row) < age($1.row) }.map { ScrollTarget(scrollID: $0.thread, rowID: $0.row.id) }
    }

    /// The stop number an id ends with, before Keep ("quote-link-note-2") or after ("…:stop-2").
    private static func stopNumber(of id: String) -> Int? {
        if isArrivingId(id) { return Int(id.dropFirst(arrivingIdPrefix.count)) }
        guard let marker = id.range(of: "stop-", options: .backwards) else { return nil }
        return Int(id[marker.upperBound...])
    }

    /// The note the card's "More" line asks for (#7101): the first stop after the cue that has a note, by name, so it is
    /// found before Keep and after it. Nil when the link has no other note.
    public static func firstMore(link: QuoteLink) -> Requested? {
        link.stops.dropFirst().first { $0.note != nil }.map { Requested(id: arrivingId($0.number), atMs: $0.atMs) }
    }

    /// The id a note of the card's link carries before Keep. Never a stored Margin's id.
    public static func arrivingId(_ number: Int) -> String { "\(arrivingIdPrefix)\(number)" }
    static let arrivingIdPrefix = "quote-link-note-"

    /// Whether `id` names a card's note before Keep (its silent card goes with the card's ✕).
    public static func isArrivingId(_ id: String) -> Bool { id.hasPrefix(arrivingIdPrefix) }

    /// Whether `layer` holds a quote link's kept notes.
    public static func isLinkNoteLayer(_ layer: ImportedCommentaryLayer) -> Bool {
        layer.isStopLayer && QuoteLinkStops.isTimePlaced(layer)
    }

    /// The notes of the card's `link` before Keep. Stop 1 sits where the card says (found, about here, or the estimate
    /// while finding); the others at their `at`. With the notes already kept (`isKept`) only the cue is returned: the kept
    /// layer draws and lists the rest.
    public static func arriving(
        link: QuoteLink, finding: QuoteLinkCardState.Finding, estimateMs: Int, isKept: Bool = false
    ) -> [Note] {
        let firstNumber = link.stops.first?.number
        return link.stops.compactMap { stop in
            let isCue = stop.number == firstNumber
            let isListed = !isKept && stop.note != nil
            guard isCue || isListed else { return nil }
            let place: (timeMs: Int?, heard: Bool)
            if isCue {
                switch finding {
                case .finding: place = (estimateMs, false)
                case .found(let startMs): place = (startMs, true)
                case .aboutHere(let atMs, _): place = (atMs, false)
                }
            } else {
                place = (stop.atMs, false)
            }
            return Note(
                id: arrivingId(stop.number), number: stop.number, note: stop.note, quote: stop.quote, timeMs: place.timeMs,
                heard: place.heard, isCue: isCue, isListed: isListed)
        }
    }

    /// One kept note, from its stored stop (`QuoteLinkStops.records`).
    public static func kept(_ stop: ImportedCommentaryInterjection) -> Note {
        let prefix = "stop-"
        let number = stop.packageScopedId.hasPrefix(prefix) ? Int(stop.packageScopedId.dropFirst(prefix.count)) ?? 0 : 0
        let words = stop.approvedTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        return Note(
            id: stop.id, number: number, note: words.isEmpty ? nil : words, quote: stop.anchorEvidence.exactText,
            timeMs: stop.resolution.localMediaTimeMs, heard: stop.resolution.evidenceClass == .transcriptVerified)
    }

    /// An item's imported Margins split in two: the Margins of every layer not removed that is not a link-note layer
    /// (drawn as Margins), and the notes of its live link-note layers, in place order (drawn as link notes).
    public static func partition(
        layers: [ImportedCommentaryLayer], records: [String: [ImportedCommentaryInterjection]]
    ) -> (margins: [ImportedCommentaryInterjection], linkNotes: [Note]) {
        var margins: [ImportedCommentaryInterjection] = []
        var notes: [Note] = []
        for layer in layers where layer.deletedAt == nil {
            let stops = records[layer.id] ?? []
            if isLinkNoteLayer(layer) {
                if layer.isLiveStopLayer { notes += stops.map(kept) }
            } else {
                margins += stops
            }
        }
        return (margins, inPlaceOrder(notes))
    }

    /// The card's notes and the kept notes as one list for the bar and for play-through. A kept note with the cue's number
    /// at the cue's place (within `QuoteHeardMatch.samePlaceMs`, or either unplaced) is the cue kept: one diamond, and no
    /// silent card for a note the card already shows (#6505 review).
    public static func combined(arriving: [Note], kept: [Note]) -> [Note] {
        guard let cue = arriving.first(where: \.isCue) else { return inPlaceOrder(arriving + kept) }
        let rest = kept.filter { note in
            guard note.number == cue.number else { return true }
            guard let a = note.timeMs, let b = cue.timeMs else { return false }
            return abs(a - b) >= QuoteHeardMatch.samePlaceMs
        }
        return inPlaceOrder(arriving + rest)
    }

    /// Earliest first, unplaced last, ties by number.
    public static func inPlaceOrder(_ notes: [Note]) -> [Note] {
        notes.sorted { lhs, rhs in
            let left = lhs.timeMs ?? .max, right = rhs.timeMs ?? .max
            return left == right ? lhs.number < rhs.number : left < right
        }
    }

    // MARK: Words

    /// "Link note · about 31:05" for a guessed place, "Link note · 31:05" for a heard one, "Link note" with none.
    public static func eyebrow(timeMs: Int?, heard: Bool) -> String {
        guard let timeMs else { return name }
        let clock = QuoteLinkCardState.clock(timeMs)
        return heard ? "\(name) · \(clock)" : "\(name) · about \(clock)"
    }

    /// The place on its own line under a note on the large-text card (#6917): "About 31:05" for a guessed place,
    /// "At 31:05" for a heard one, nil with none.
    public static func placeLine(timeMs: Int?, heard: Bool) -> String? {
        guard let timeMs else { return nil }
        return "\(heard ? "At" : "About") \(QuoteLinkCardState.clock(timeMs))"
    }

    /// VoiceOver's name for a diamond or a row: "Link note, about 31 minutes" (Design "VoiceOver"), to the nearest minute.
    public static func accessibilityLabel(timeMs: Int?) -> String {
        guard let timeMs else { return name }
        let minutes = Int((Double(max(0, timeMs)) / 60_000).rounded())
        if minutes == 0 { return "\(name), near the start" }
        let hours = minutes / 60, rest = minutes % 60
        var words: [String] = []
        if hours > 0 { words.append(hours == 1 ? "1 hour" : "\(hours) hours") }
        if rest > 0 || hours == 0 { words.append(rest == 1 ? "1 minute" : "\(rest) minutes") }
        return "\(name), about \(words.joined(separator: " "))"
    }

    /// The quote's first `maxWords` words in curly quotes, "…" before the closing mark when cut. Quote marks at its ends
    /// are stripped first and whitespace is collapsed. Nil for no quote or one with no words.
    public static func opening(of quote: String?, maxWords: Int = openingWords) -> String? {
        guard let quote, maxWords > 0 else { return nil }
        let marks: Set<Character> = ["\"", "'", "“", "”", "‘", "’", "«", "»", "„"]
        var text = Substring(quote.trimmingCharacters(in: .whitespacesAndNewlines))
        while let first = text.first, marks.contains(first) { text = text.dropFirst() }
        while let last = text.last, marks.contains(last) { text = text.dropLast() }
        let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        guard !words.isEmpty else { return nil }
        if words.count <= maxWords { return "“\(words.joined(separator: " "))”" }
        return "“\(words.prefix(maxWords).joined(separator: " "))…”"
    }

    // MARK: The bar

    /// The diamonds on a podcast bar measured in seconds. A note with no place has none.
    public static func barMarks(_ notes: [Note]) -> [PlaybackBarLayout.LinkNote] {
        notes.compactMap { note in
            guard let timeMs = note.timeMs else { return nil }
            return PlaybackBarLayout.LinkNote(
                id: note.id, position: Double(max(0, timeMs)) / 1_000, isCue: note.isCue, isEstimate: !note.heard,
                accessibilityLabel: note.accessibilityLabel)
        }
    }

    /// The band over the stretch being listened to while the card says "Finding these words…", in seconds, inside the
    /// episode. Nil with no window, or none inside a known length.
    public static func band(window: QuoteSearchPlan.Window?, durationMs: Int?) -> PlaybackBarContent.Band? {
        guard let window, window.lengthMs > 0 else { return nil }
        let end = durationMs.map { min(window.endMs, $0) } ?? window.endMs
        let start = max(0, window.startMs)
        guard end > start else { return nil }
        return PlaybackBarContent.Band(start: Double(start) / 1_000, end: Double(end) / 1_000)
    }

    // MARK: Reached in play

    /// The note the playhead reached in this tick, moving forward from `previousMs` to `currentMs`: the last one in
    /// `(previousMs, currentMs]`. Never the cue (its card is up) and never a note with no place. The caller rules out
    /// seeks and jumps.
    public static func crossed(_ notes: [Note], previousMs: Int?, currentMs: Int?) -> Note? {
        guard let previousMs, let currentMs, currentMs > previousMs else { return nil }
        return inPlaceOrder(notes).last { note in
            guard !note.isCue, let timeMs = note.timeMs else { return false }
            return timeMs > previousMs && timeMs <= currentMs
        }
    }

    /// Whether a note reached in play may raise its card over `landing`, the landing already set (#6653 audit). A free
    /// slot, a dismissed card and a card whose 30 s are over all give way, and so does another link note's card: notes 15 s
    /// apart each get theirs. A friend's card or a stop's that is still up keeps the slot.
    public static func mayRaise(over landing: SilentMarginLanding?, playheadMs: Int) -> Bool {
        guard let landing else { return true }
        if landing.isDismissed || !landing.isShowing(playhead: playheadMs) { return true }
        return landing.subject.floatsOverPane
    }

    /// The silent-stop card for a note the playhead reached (screen 9): "Link note · about 31:05" over the note, for 30 s
    /// of the episode (`SilentMarginLanding.showingMs`), nothing read aloud. Nil for a note with no place.
    public static func landing(_ note: Note, itemId: String) -> SilentMarginLanding? {
        guard let timeMs = note.timeMs else { return nil }
        return SilentMarginLanding(
            itemId: itemId, marginId: note.id, subject: .linkNote(atMs: timeMs), words: note.note ?? note.quoteOpening,
            isApproximate: !note.heard, position: timeMs, unit: .milliseconds)
    }
}

extension PlaybackNowMargins.Margin {
    /// A quote link's note among the Now tab's Nearby Margins (#6505), counting down like a friend's Margin ("in about
    /// 1:20" for a guessed place). Nil for a note with no place.
    public init?(linkNote note: QuoteLinkNotes.Note) {
        guard let timeMs = note.timeMs else { return nil }
        self.init(id: note.id, position: Double(max(0, timeMs)) / 1_000, origin: .shared, isApproximate: !note.heard)
    }
}
