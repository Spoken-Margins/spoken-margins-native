import Foundation

/// The stops a link list's entries may carry (#5475, Design "The format"): a few passages of a long article that the
/// listener's AI, or a person, marked as worth hearing, each with the passage's opening words and one line on why.
///
/// ```json
/// {
///   "schemaVersion": "spoken-margins.link-list.v1",
///   "by": "Claude",
///   "entries": [
///     { "url": "https://example.org/rsi-review", "title": "How Close Is Recursive Self-Improvement?",
///       "stops": [ { "quote": "The case for a fast takeoff rests almost entirely on one assumption",
///                    "note": "The one-paragraph claim the whole review defends" } ] }
///   ]
/// }
/// ```
///
/// Every field here is optional in `link-list.v1`: a build without stops reads the list as a plain brief, because
/// `LinkListFile` ignores fields it doesn't know. `LinkListFile.recognize` reads the stops with this type and keeps
/// them on `LinkListFile.stopReply`, so every route that finds a list (Paste & go, the Library card, Your AI's Paste
/// row, Choose a File, the Quick Folder, Shortcuts) finds its stops too. Pure: no store, no text, no network.
public struct StopLayerReply: Equatable, Sendable {
    /// Who wrote the stops. Self-declared: the listener pasted it.
    public enum Maker: String, Equatable, Sendable {
        case ai
        case person
    }

    public struct Stop: Equatable, Sendable {
        /// The passage's opening words, NFC, trimmed, at most `maxQuoteCharacters`.
        public var quote: String
        /// Why it's worth hearing, trimmed and cut at a word to `maxNoteCharacters`. For a decision, the question.
        public var note: String
        /// The AI says the passage repeats something the listener has already heard (#5872): an offer to skip it, never
        /// a skip. From `"heard": true`.
        public var heard: Bool
        /// For audio: the AI's guess at where the passage starts, in milliseconds, from `"at"` (seconds, or "h:mm:ss" /
        /// "m:ss"). Used only when the quote can't be found in a timed transcript, and then the stop says "About here".
        public var atMs: Int?
        /// For audio: the publisher chapter the passage is in, from `"chapter"`, the last fallback for its place.
        public var chapter: String?
        /// The AI says the source's useful part ends here (#6468): from `quote` on, the rest repeats what the listener has
        /// heard or drifts from the topic, and the note says why. An offer to move on, never a skip, and never a place
        /// Next Stop or Skim goes to. From `"end": true`; it wins over `heard`.
        public var end: Bool
        /// The assistant's question on this stop (#6345), or nil for a plain stop. Never on a person's set, and never on an
        /// end mark (#6468), which is no place to go to: `end` wins over `decision`, as it does over `heard`.
        public var decision: StopDecision?

        public init(
            quote: String, note: String, heard: Bool = false, atMs: Int? = nil, chapter: String? = nil, end: Bool = false,
            decision: StopDecision? = nil
        ) {
            self.quote = quote
            self.note = note
            self.heard = heard && !end
            self.atMs = atMs
            self.chapter = chapter
            self.end = end
            self.decision = end ? nil : decision
        }
    }

    /// A stop the reply listed that is never placed, and why (shown on the sheet under "Not found in this copy").
    public struct DroppedStop: Equatable, Sendable {
        /// The stop's note when it had one, so the listener can tell which it was.
        public var note: String?
        public var reason: String

        public init(note: String?, reason: String) {
            self.note = note
            self.reason = reason
        }
    }

    public struct Entry: Equatable, Sendable {
        /// The entry's https link, trimmed, or nil for a brought-in item (a PDF, a book, pasted text) named by `title`.
        public var url: String?
        public var title: String?
        /// The kept stops, in the reply's order, at most `maxStops`.
        public var stops: [Stop]
        /// The stops that came without their words.
        public var dropped: [DroppedStop]

        public init(url: String?, title: String?, stops: [Stop], dropped: [DroppedStop] = []) {
            self.url = url
            self.title = title
            self.stops = stops
            self.dropped = dropped
        }
    }

    public static let maxStops = 12
    public static let minQuoteCharacters = 24
    public static let maxQuoteCharacters = 1_000
    public static let maxNoteCharacters = 200
    public static let maxByCharacters = 40

    public static let noWordsReason = "Not added. It came without its words."
    public static let shortWordsReason = "Not added. Its words are too few to find."

    /// The contributor's name from `by`, or nil.
    public var by: String?
    public var madeBy: Maker
    /// Whether the listener wants these stops' notes read aloud when playback reaches them (`true`) or only shown, with
    /// the tone and the card (`false`), as they told their AI (#6476). Nil when the reply doesn't say: the set then
    /// follows the item's Autoplay, as before. Read from the list's optional `readAloud`; older builds ignore it.
    public var readAloud: Bool?
    /// Only the entries that carried a `stops` list, in the reply's order.
    public var entries: [Entry]

    public init(by: String? = nil, madeBy: Maker = .ai, readAloud: Bool? = nil, entries: [Entry]) {
        self.by = by
        self.madeBy = madeBy
        self.readAloud = readAloud
        self.entries = entries
    }

    /// How many of the kept stops ask the listener something (#6345).
    public var decisionCount: Int { entries.reduce(0) { $0 + $1.stops.filter { $0.decision != nil }.count } }

    /// How many stops the reply placed nothing yet: kept stops across entries.
    public var stopCount: Int { entries.reduce(0) { $0 + $1.stops.count } }

    /// The name a stop layer goes by: `by`, else "your AI" (or "a friend" for a person's set with no name).
    public var contributorName: String { by ?? (madeBy == .person ? "a friend" : "your AI") }

    /// The Autoplay a stop set from this reply starts with: read aloud (`.guided`), shown with the tone (`.companion`, what
    /// the Autoplay menu's Off writes), or nil to follow the item's choice.
    public var revealMode: ImportedCommentaryRevealMode? {
        readAloud.map { $0 ? .guided : .companion }
    }

    /// A reply that came back the long way for one item (iOS ended the app during the chat, so it arrived through Paste &
    /// go or the Library card instead of the sheet): one entry, with stops, and no list `title`. It opens Preview for its
    /// item instead of arriving as a brief.
    public func isPerItemReply(listTitle: String?, listEntryCount: Int) -> Bool {
        let titled = !(listTitle?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return !titled && entries.count == 1 && listEntryCount <= 1 && !(entries.first?.stops.isEmpty ?? true)
    }

    /// `readAloud` only when it is a JSON `true` or `false`. Anything else (a string, a number, null) is no choice, so a
    /// reply that spells it oddly still adds its stops and follows the item's Autoplay.
    static func readAloud(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber else { return nil }
        // JSONSerialization hands back true/false as a boolean NSNumber (type "c", on Apple's Foundation and on Linux's),
        // and 0 or 1 as an integer one: only the first counts.
        guard String(cString: number.objCType) == "c" else { return nil }
        return number.boolValue
    }

    /// Reads the stops of a parsed link list object (`LinkListFile.recognize` has already checked its `schemaVersion`).
    /// Nil when no entry carries a `stops` list.
    static func read(object: [String: Any], rawEntries: [Any]) -> StopLayerReply? {
        let madeBy: Maker = (object["madeBy"] as? String)?.lowercased() == "person" ? .person : .ai
        var entries: [Entry] = []
        for raw in rawEntries {
            guard let fields = raw as? [String: Any], let rawStops = fields["stops"] as? [Any] else { continue }
            let url = (fields["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (fields["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            var stops: [Stop] = []
            var dropped: [DroppedStop] = []
            var decisionIds: Set<String> = []
            for rawStop in rawStops {
                let stopFields = rawStop as? [String: Any]
                let note = (stopFields?["note"] as? String).flatMap(cleanNote)
                guard let quote = (stopFields?["quote"] as? String).flatMap(cleanQuote), let note else {
                    dropped.append(DroppedStop(note: note, reason: noWordsReason))
                    continue
                }
                guard quote.count >= minQuoteCharacters else {
                    dropped.append(DroppedStop(note: note, reason: shortWordsReason))
                    continue
                }
                guard stops.count < maxStops else { continue }
                // Decisions are only ever an assistant's (#6345): a person's set keeps the stop and drops the question.
                // An end mark (#6468) asks nothing, and its stop's number is not used up as a decision's id.
                let end = isTrue(stopFields?["end"])
                let decision = madeBy == .ai && !end
                    ? StopDecision.read(stopFields?["decision"], number: stops.count + 1, taken: decisionIds) : nil
                if let decision { decisionIds.insert(decision.id) }
                stops.append(Stop(
                    quote: quote, note: note, heard: (stopFields?["heard"] as? Bool) ?? false,
                    atMs: stopFields?["at"].flatMap(parseAt),
                    chapter: (stopFields?["chapter"] as? String).flatMap(cleanChapter),
                    end: end, decision: decision))
            }
            entries.append(Entry(
                url: (url?.isEmpty ?? true) ? nil : url,
                title: (title?.isEmpty ?? true) ? nil : title,
                stops: stops, dropped: dropped))
        }
        guard !entries.isEmpty else { return nil }
        let by = cleanedBy(object["by"])
        return StopLayerReply(by: by, madeBy: madeBy, readAloud: readAloud(object["readAloud"]), entries: entries)
    }

    /// Only a JSON `true`: `"true"`, `1` and anything else are false, so an AI's odd spelling never marks a stop.
    static func isTrue(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber else { return false }
        // JSONSerialization gives true/false as a boolean NSNumber (type "c", on Apple's Foundation and Linux's), 1 as an integer.
        return String(cString: number.objCType) == "c" && number.boolValue
    }

    /// The list's `"by"` as the app shows it: one line cleaned as the `why` lines are (`CollectionEntryWhys.oneLine`: no
    /// `\r`, no direction overrides or other characters that show nothing), cut to `maxByCharacters`; nil when not a
    /// string or empty. The entries' `why` lines (#6467) name their writer with it too.
    public static func cleanedBy(_ value: Any?) -> String? {
        (value as? String)
            .map(CollectionEntryWhys.oneLine)
            .flatMap { $0.isEmpty ? nil : String($0.prefix(maxByCharacters)).trimmingCharacters(in: .whitespaces) }
    }

    /// The longest `at` a stop may give: 24 hours.
    public static let maxAtMs = 24 * 60 * 60 * 1_000
    public static let maxChapterCharacters = 120

    /// `"at"` as milliseconds: a number of seconds (`754`, `754.5`), or a clock (`"12:34"`, `"1:02:03"`, `"754"`). Nil for
    /// anything else, a negative time or one past `maxAtMs`.
    public static func parseAt(_ value: Any) -> Int? {
        var seconds: Double?
        if value is Bool, !(value is NSNumber) {
            return nil
        } else if let number = value as? Int {
            seconds = Double(number)
        } else if let number = value as? Double {
            seconds = number
        } else if let text = (value as? String)?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard (1...3).contains(parts.count) else { return nil }
            var total = 0.0
            for (index, part) in parts.enumerated() {
                guard let piece = Double(part), piece >= 0, index == parts.count - 1 || piece == piece.rounded() else { return nil }
                if index > 0, piece >= 60 { return nil }
                total = total * 60 + piece
            }
            seconds = total
        }
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        let ms = Int((seconds * 1_000).rounded())
        return ms <= maxAtMs ? ms : nil
    }

    static func cleanChapter(_ text: String) -> String? {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return flat.isEmpty ? nil : String(flat.prefix(maxChapterCharacters))
    }

    /// The quote as it is looked for: NFC (a reply's decomposed accents match the article's composed ones), trimmed,
    /// at most `maxQuoteCharacters` (its opening words still find the passage). Nil when empty.
    static func cleanQuote(_ text: String) -> String? {
        let trimmed = text.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxQuoteCharacters))
    }

    /// The note on one line, cut at a word to `maxNoteCharacters` with "…". Nil when empty.
    static func cleanNote(_ text: String) -> String? {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return nil }
        guard flat.count > maxNoteCharacters else { return flat }
        let room = String(flat.prefix(maxNoteCharacters - 1))
        let cut = room.lastIndex(where: \.isWhitespace).map { String(room[..<$0]) } ?? room
        return cut.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) + "…"
    }

    /// Normalized for matching a URL-less entry to a Library item by title, the same on both sides however the AI echoes
    /// it: the prompt gives it with `"` as `'` and newlines folded (`GoodPartsPrompt.make`), and an AI may curl or drop
    /// the quotes, write "..." for "…", a plain hyphen for a dash, drop the accents or add a full stop. NFC, case and
    /// accents folded, quotes dropped, dashes as "-", "&" as "and", whitespace collapsed, and trailing punctuation trimmed.
    public static func titleKey(_ title: String) -> String {
        let folded = title.precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "\u{2026}", with: "...")
            .replacingOccurrences(of: "&", with: " and ")
        let mapped = String(folded.compactMap { character -> Character? in
            if titleQuotes.contains(character) { return nil }
            return titleDashes.contains(character) ? "-" : character
        })
        return mapped.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?,;:").union(.whitespaces))
    }

    /// A key's title before its subtitle or site name (the first ":", " - ", " | " or " · "), for an AI that drops or adds
    /// one. Nil when the key has none.
    public static func mainTitleKey(_ key: String) -> String? {
        let cut = [":", " - ", " | ", " \u{B7} "].compactMap { key.range(of: $0)?.lowerBound }.min()
        guard let cut else { return nil }
        let main = key[..<cut].trimmingCharacters(in: .whitespaces)
        return main.isEmpty ? nil : main
    }

    private static let titleQuotes: Set<Character> = [
        "\"", "'", "`", "\u{B4}", "\u{AB}", "\u{BB}", "\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}", "\u{201C}", "\u{201D}",
        "\u{201E}", "\u{201F}", "\u{2039}", "\u{203A}", "\u{2032}", "\u{2033}",
    ]
    private static let titleDashes: Set<Character> = ["\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}", "\u{2212}"]
}

extension LinkListText {
    /// The stops a pasted reply carries (#5475), nil when it holds no link list with stops. For a route that takes other
    /// text too (the Conversation paste), so it checks for a stops block before its own import.
    public static func stopReply(in text: String) -> StopLayerReply? {
        guard mightContain(text), case .linkList(let list) = find(in: text), let reply = list.stopReply, reply.stopCount > 0 else { return nil }
        return reply
    }
}
