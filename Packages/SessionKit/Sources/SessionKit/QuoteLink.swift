import Foundation

/// A link an AI writes to open a podcast episode at a passage it quoted, with up to five short notes (#6376,
/// `docs/quote-links.md`): `https://spokenmargins.com/q#episode=…&at=23:10&quote=…&note=…&by=Claude`.
///
/// Everything after `#` stays on the device. Pure: no network, no store. The app finds the quote with `QuoteHeardMatch`
/// and `QuoteSearchPlan`; the web and the server follow the same rules and read the same fixture table
/// (`Contracts/fixtures/quote-link/`).
public struct QuoteLink: Equatable, Sendable {
    /// The longest link, measured as written on the site host (`canonicalPrefix` and the `#` part), so the same link is
    /// as long in the app, on the other host, with a trailing slash, and on the web after the site's redirect.
    public static let maxLinkCharacters = 2_000
    /// A quote link as the format writes it, up to its `#` part.
    public static let canonicalPrefix = "https://spokenmargins.com/q#"
    public static let maxStops = 5
    public static let minQuoteWords = 10
    public static let maxQuoteWords = 40
    public static let maxNoteCharacters = 140
    public static let maxByCharacters = 40
    /// The longest `at`: 24 hours.
    public static let maxAtMs = 24 * 60 * 60 * 1_000
    /// The hosts a quote link may be on: the same as share links.
    public static let hosts: Set<String> = ["spokenmargins.com", "spokenmargins.proximitytoprogress.com"]

    public struct Stop: Equatable, Sendable {
        /// 1 for the first stop (`at`, `quote`, `note`), 2 to 5 for the numbered ones.
        public var number: Int
        public var atMs: Int?
        /// The quote when it had 10 to 40 words, NFC, on one line.
        public var quote: String?
        public var note: String?
        /// The stop came with a quote too short or too long to look for: it opens at `atMs`, "about here".
        public var quoteRefused: Bool

        public init(number: Int, atMs: Int? = nil, quote: String? = nil, note: String? = nil, quoteRefused: Bool = false) {
            self.number = number
            self.atMs = atMs
            self.quote = quote
            self.note = note
            self.quoteRefused = quoteRefused
        }
    }

    public enum Refusal: Error, Equatable, Sendable {
        case notAQuoteLink
        case tooLong
        case noEpisode

        /// What the listener reads.
        public var words: String {
            switch self {
            case .notAQuoteLink: return "This isn't a Spoken Margins quote link."
            case .tooLong: return "This link is too long to open. Ask for a shorter one."
            case .noEpisode: return "This link doesn't say which episode to open."
            }
        }
    }

    /// The episode's https address, as the link gave it.
    public var episode: URL
    /// Who wrote it, self-declared.
    public var by: String?
    /// In number order; the first is where the episode opens. May be empty: the link opens the episode at its start.
    public var stops: [Stop]

    public init(episode: URL, by: String? = nil, stops: [Stop] = []) {
        self.episode = episode
        self.by = by
        self.stops = stops
    }

    /// Whether `url` is a quote link's address (`/q` on a Spoken Margins host), whatever its fragment says. The app
    /// routes these before share links (`/l/`), which share the hosts.
    public static func isQuoteLinkAddress(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), hosts.contains(host) else { return false }
        let path = url.path
        return path == "/q" || path == "/q/"
    }

    public static func parse(_ url: URL) -> Result<QuoteLink, Refusal> {
        guard isQuoteLinkAddress(url) else { return .failure(.notAQuoteLink) }
        let fragment = url.fragment(percentEncoded: true) ?? ""
        guard canonicalPrefix.count + fragment.count <= maxLinkCharacters else { return .failure(.tooLong) }
        return parse(fragment: fragment)
    }

    /// The fragment alone (`episode=…&at=…`), percent-encoded as it arrived.
    public static func parse(fragment: String) -> Result<QuoteLink, Refusal> {
        guard fragment.count <= maxLinkCharacters else { return .failure(.tooLong) }
        var fields: [String: String] = [:]
        for pair in fragment.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = decode(parts[0]), !key.isEmpty, fields[key] == nil else { continue }
            fields[key] = parts.count > 1 ? (decode(parts[1]) ?? "") : ""
        }
        guard let episodeText = fields["episode"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              let episode = URL(string: episodeText), episode.scheme?.lowercased() == "https",
              let host = episode.host, !host.isEmpty
        else { return .failure(.noEpisode) }

        var stops: [Stop] = []
        for number in 1...maxStops {
            let suffix = number == 1 ? "" : String(number)
            let atMs = fields["at" + suffix].flatMap(parseAt)
            let note = fields["note" + suffix].flatMap(cleanNote)
            var quote: String?
            var refused = false
            if let raw = fields["quote" + suffix].flatMap(oneLine) {
                let words = raw.split(whereSeparator: \.isWhitespace).count
                if (minQuoteWords...maxQuoteWords).contains(words) { quote = raw } else { refused = true }
            }
            guard quote != nil || note != nil || refused else { continue }
            stops.append(Stop(number: number, atMs: atMs, quote: quote, note: note, quoteRefused: refused))
        }
        let by = fields["by"].flatMap(oneLine).map { String($0.prefix(maxByCharacters)) }
        return .success(QuoteLink(episode: episode, by: by, stops: stops))
    }

    /// `at` as milliseconds: seconds (`1390`, `1390.5`) or a clock (`23:10`, `1:02:03`). Nil for anything else.
    public static func parseAt(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for (index, part) in parts.enumerated() {
            let isLast = index == parts.count - 1
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && ($0.isNumber || (isLast && $0 == ".")) }),
                  let piece = Double(part), piece.isFinite
            else { return nil }
            if index > 0, piece >= 60 { return nil }
            if !isLast, piece != piece.rounded() { return nil }
            total = total * 60 + piece
        }
        let ms = Int((total * 1_000).rounded())
        return ms <= maxAtMs ? ms : nil
    }

    /// The same link as a one-entry link list with stops (`docs/link-list-format.md`): one format, two spellings.
    public func linkListJSON() -> Data {
        var entry: [String: Any] = ["url": episode.absoluteString]
        let listStops: [[String: Any]] = stops.map { stop in
            var fields: [String: Any] = [:]
            if let quote = stop.quote { fields["quote"] = quote }
            if let note = stop.note { fields["note"] = note }
            if let atMs = stop.atMs { fields["at"] = Double(atMs) / 1_000 }
            return fields
        }
        if !listStops.isEmpty { entry["stops"] = listStops }
        var list: [String: Any] = ["schemaVersion": "spoken-margins.link-list.v1", "entries": [entry]]
        if let by { list["by"] = by }
        return (try? JSONSerialization.data(withJSONObject: list, options: [.sortedKeys])) ?? Data()
    }

    private static func decode(_ text: Substring) -> String? {
        String(text).replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }

    private static func oneLine(_ text: String) -> String? {
        let flat = text.precomposedStringWithCanonicalMapping
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return flat.isEmpty ? nil : flat
    }

    /// Trimmed, one line, cut at a word to at most `maxNoteCharacters` with its ellipsis.
    static func cleanNote(_ text: String) -> String? {
        guard let flat = oneLine(text) else { return nil }
        guard flat.count > maxNoteCharacters else { return flat }
        let cut = flat.prefix(maxNoteCharacters - 1)
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > maxNoteCharacters / 2 {
            return String(cut[..<space]) + "…"
        }
        return String(cut) + "…"
    }
}
