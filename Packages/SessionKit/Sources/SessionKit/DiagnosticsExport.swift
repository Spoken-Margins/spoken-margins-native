import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// What the diagnostics export carries and what it leaves out (#968). This export is the one place a
/// tester sends data out of the app, so the redaction rules are the product: the app reads its state,
/// and this type decides which of it is allowed to leave the phone.
public enum DiagnosticsExport {
    public static let schemaVersion = "spoken-margins.diagnostics.v1"

    /// The values only the running app can read. They are set after everything else, so a live or stored
    /// entry with the same key never overrides them. Their values are not redacted by key, but the two event
    /// logs are redacted like any other value and their record-time tokens salted (see `eventLog`).
    public struct Fixed: Equatable, Sendable {
        public var developerBuild: String
        /// `nil` leaves the key out of the export, even if a live or stored entry had one.
        public var developerRecording: String?
        /// `nil` leaves the key out of the export, even if a live or stored entry had one, and leaves out
        /// `responsiveness`, which is summed from these events.
        public var playbackEvents: String?
        public var exportedAt: Date
        public var playbackStatus: String
        public var sessionPhase: String
        public var targetType: String?
        public var pendingAIJobs: Int
        /// `PresentationLedger.summaryText`: how many sheets and covers were built again while open (#4337).
        public var screenRebuilds: String
        /// `DiskWriteLedger.summaryText`: bytes the app wrote, by source and day (#4389).
        public var diskWritesBySource: String
        /// How many followed shows sit in two or more lists (#4046). Only a count, no names. `nil` (the lists couldn't be
        /// read) leaves the key out.
        public var listsShowsInTwoOrMore: Int?

        public init(
            developerBuild: String,
            developerRecording: String?,
            playbackEvents: String?,
            exportedAt: Date,
            playbackStatus: String,
            sessionPhase: String,
            targetType: String?,
            pendingAIJobs: Int,
            screenRebuilds: String = PresentationLedger().summaryText,
            diskWritesBySource: String = DiskWriteLedger().summaryText,
            listsShowsInTwoOrMore: Int? = nil
        ) {
            self.developerBuild = developerBuild
            self.developerRecording = developerRecording
            self.playbackEvents = playbackEvents
            self.exportedAt = exportedAt
            self.playbackStatus = playbackStatus
            self.sessionPhase = sessionPhase
            self.targetType = targetType
            self.pendingAIJobs = pendingAIJobs
            self.screenRebuilds = screenRebuilds
            self.diskWritesBySource = diskWritesBySource
            self.listsShowsInTwoOrMore = listsShowsInTwoOrMore
        }
    }

    /// Live diagnostics under these exact names hold text the listener typed, pasted or chose, so they
    /// never leave the phone.
    public static func keyMayContainUserContent(_ key: String) -> Bool {
        [
            "lastStatus",
            "recentFailure",
            "quickAccessFolder",
            "lastSourceLinkClipboardPaste",
            "lastBrowserTextSource",
            "lastSharedPDFImport"
        ].contains(key)
    }

    /// Live diagnostics under these exact names hold a library item id. For a web import that id is the page
    /// title plus the start of its address (#2850), so the value leaves as a token.
    static let keysHoldingAnItemId: Set<String> = [
        "lastImport",
        "lastBrowserTextImport",
        "lastBackgroundBrowserTextImport",
        "lastBackgroundSourceLinkImport",
        "lastSourceLinkImport",
        "lastGeneratedMapItem"
    ]

    /// A media type as a feed declares it (`text/vtt`). The attribute is the publisher's free text, so anything that
    /// isn't shaped like a type leaves as `other` (#7212).
    public static func mediaType(_ declared: String) -> String {
        let plain = declared.count <= 80 && declared.range(
            of: #"^[A-Za-z0-9.+-]+/[A-Za-z0-9.+-]+$"#, options: .regularExpression) != nil
        return plain ? declared : "other"
    }

    /// A footnote's label is a number or the author's own `[^word]`. A number is kept; a word leaves as a token.
    public static func footnoteLabel(_ label: String) -> String {
        !label.isEmpty && label.count <= 6 && label.allSatisfy(\.isNumber) ? label : token(label)
    }

    /// Short, non-reversible token for an id that may be a title or an address. Without a salt it is a plain
    /// hash, which the app uses at record time. At export every token is salted with a value made for that one
    /// export and never written to it (#3548), so a posted token can't be checked against a guessed title and
    /// two exports of one library share no tokens. Inside one export the same id gives the same token in a key
    /// and in a value, so entries about one item still line up.
    public static func token(_ id: String, salt: Data? = nil) -> String {
        // The salt goes in as hex text in front of the id, so this stays the plain `SHA256.hash(data: Data(x.utf8))`
        // shape that scripts/main_thread_reads.py knows is a short in-memory hash, not file work.
        let combined = (salt?.map { String(format: "%02x", $0) }.joined() ?? "") + id
        return SHA256.hash(data: Data(combined.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    /// A fresh salt for one export.
    public static func newSalt() -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }

    /// `name:<id>` keys keep the name and carry the id as a token. Only the first colon splits, because the
    /// id itself may hold colons (a title, the `https:` of an address).
    static func exportedKey(_ key: String, salt: Data?) -> String {
        guard let colon = key.firstIndex(of: ":") else { return key }
        let suffix = key[key.index(after: colon)...]
        guard !suffix.isEmpty else { return key }
        // A per-Margin key is already `<hashed session token>/<Margin id>` (PodcastAnchorCaptureDiagnostics).
        if suffix.range(of: #"^[0-9a-f]{8}/[0-9A-Za-z-]+$"#, options: .regularExpression) != nil { return key }
        return "\(key[..<colon]):\(token(String(suffix), salt: salt))"
    }

    /// `none` and an empty value say no item; anything else under an item-id key is an id.
    static func exportedValue(forKey key: String, _ value: String, salt: Data?) -> String {
        if keysHoldingAnItemId.contains(key), !value.isEmpty, value != "none" { return token(value, salt: salt) }
        if key.hasPrefix("sourceEntryImport:"), value.hasPrefix("item:") {
            // `item:<id>,subscription:<id>`: the item id is the part that can carry a title.
            let rest = value.dropFirst("item:".count)
            let end = rest.range(of: ",subscription:")?.lowerBound ?? rest.endIndex
            // The subscription id is an unsalted hash of the feed's address, so it gets this export's salt too (#7212).
            let tail = String(rest[end...])
            guard let marker = tail.range(of: ",subscription:") else { return "item:\(token(String(rest[..<end]), salt: salt))\(tail)" }
            let after = tail[marker.upperBound...]
            let stop = after.firstIndex(of: ",") ?? after.endIndex
            return "item:\(token(String(rest[..<end]), salt: salt)),subscription:\(token(String(after[..<stop]), salt: salt))\(after[stop...])"
        }
        return value
    }

    /// A library item id, or a session id built from one. A web import's id starts with the page title and an
    /// Obsidian id with the file name, so the shape is what gives them away, wherever in the export they sit
    /// (#3548). Values from outside the key lists can't be told apart by their key, so the scrubber reads the value.
    private static let itemIdPattern = try! NSRegularExpression(
        pattern: #"(?i)(?:(?<![A-Za-z0-9])|(?<=\\[nrt]))(?:session-)?item-[\p{L}\p{N}\p{M}_-]+"#
    )

    /// What ends a path's last name besides a file extension: a line end, a quote, a bracket or punctuation.
    private static let pathBreak = #"\n"'\x{2018}\x{2019}\x{201C}\x{201D}<>|;:,)\]\}"#
    /// `/Users/…`, `/private/…`, `/var/…`, `/tmp/…`, `/Volumes/…`, `/Library/…`, `/Applications/…` and `/home/…`. A name may hold spaces (iCloud Drive's
    /// "Mobile Documents", "Application Support", a folder the listener named). The path runs over a space when
    /// the next word has a slash in it, and ends with a last name, up to six words, that has a file extension (#3548). A
    /// folder with a space as the very last name, and no extension, loses its last word to the sentence.
    private static let pathPattern = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9._~%-])/(?:private|Users|var|tmp|Volumes|Library|Applications|home)/[^\s\#(pathBreak)]*(?: +[^\s\#(pathBreak)]*/[^\s\#(pathBreak)]*)*(?:(?: +[^\s\#(pathBreak)/]+){0,5} +[^\s\#(pathBreak)/]*\.[A-Za-z0-9]{1,6}(?![^\s\#(pathBreak)]))?"#
    )
    /// A file name in quotes, as system errors write it: `The file "Family Taxes 2025.pdf" couldn't be opened.`
    private static let quotedFileNamePattern = try! NSRegularExpression(
        pattern: #"([\x{201C}"])[^\x{201D}"\n]{1,200}\.[A-Za-z0-9]{1,6}([\x{201D}"])"#
    )
    /// A 12 or 16 hex-digit token made at record time (an unsalted hash of an id, of toast text or of an error).
    private static let recordTokenPattern = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9])(?<!<id:)[0-9a-f]{12}(?:[0-9a-f]{4})?(?![A-Za-z0-9])"#
    )

    /// An address with a scheme, in any case and any scheme (`https://`, `FILE://`, `obsidian://`), also percent-encoded,
    /// and the schemes that take no `//`. The path rule runs first, so `file://<redacted-path>` is left as it is.
    private static let schemeAddressPattern = try! NSRegularExpression(
        pattern: #"(?i)(?:(?<![a-z0-9+.-])[a-z0-9+.-]++(?::|%3a)(?://|%2f%2f)(?!<redacted-path>)|(?<![a-z0-9+.-])(?:mailto|tel|sms|data|magnet|spotify|podcast):(?=[^\s:\]]))[^\s]+"#
    )
    /// An address written without a scheme: `host.tld/…`, `//host.tld/…`, an IP address or `localhost` with a path,
    /// query or fragment, with or without `user:password@`, any `www.` name, and an email address. A host name alone
    /// is left: `File.swift:12` and `main.stuck` have the same shape. So is `#` before a number: that is an error's
    /// `domain#code` (`SafeErrorText`), the one thing the export says about a failure.
    private static let bareAddressPattern = try! NSRegularExpression(
        pattern: #"(?i)(?<![\p{L}\p{N}\p{M}_.@-])(?:(?://)?(?:[^\s/@"'<>()]{1,200}@)?(?:(?:(?:[\p{L}\p{N}\p{M}_-]+\.)+(?:xn--[a-z0-9-]+|\p{L}[\p{L}\p{M}]+)\.?|(?:\d{1,3}\.){3}\d{1,3}|localhost)(?::\d{1,5})?(?:/|\?(?=[^\s])|#(?!-?\d)(?=[^\s]))[^\s]*|www\.[\p{L}\p{N}_-]+\.[^\s]+)|[\p{L}\p{N}._%+-]{1,64}+@(?:[\p{L}\p{N}\p{M}-]+\.)+\p{L}[\p{L}\p{M}]+)"#
    )
    /// A string literal in JSON text. Possessive, so a long string can't run the matcher out of stack.
    private static let jsonStringPattern = try! NSRegularExpression(pattern: #""[^"\\]*+(?:\\.[^"\\]*+)*+""#)

    /// Web addresses, file paths, quoted file names and item ids become placeholders, wherever they sit in a
    /// value. Item ids leave as a token, so entries about one item still line up. A value that is JSON (the event
    /// logs, the voice download log, the Watch's report) is redacted one string at a time, so it stays JSON and an
    /// escaped `https:\/\/` is read as the address it is (#7212).
    public static func redactedValue(_ value: String, salt: Data? = nil) -> String {
        let bytes = Data(value.utf8)
        if let first = value.first(where: { !$0.isWhitespace }), first == "{" || first == "[",
           (try? JSONSerialization.jsonObject(with: bytes)) != nil {
            return substitutingMatches(jsonStringPattern, in: value) { match in redactedLiteral(match[0], salt: salt) }
        }
        return redactedText(value, salt: salt)
    }

    /// One JSON string literal, quotes included. It is written again only when something in it was redacted.
    private static func redactedLiteral(_ literal: String, salt: Data?) -> String {
        guard let text = try? JSONSerialization.jsonObject(with: Data(literal.utf8), options: .fragmentsAllowed) as? String else {
            return "\"<redacted>\""
        }
        let redacted = redactedValue(text, salt: salt)
        guard redacted != text else { return literal }
        guard let written = try? JSONSerialization.data(withJSONObject: redacted, options: .fragmentsAllowed) else {
            return "\"<redacted>\""
        }
        return String(decoding: written, as: UTF8.self)
    }

    private static func redactedText(_ value: String, salt: Data?) -> String {
        // A cut-off log isn't JSON, so its escaped slashes are read here.
        var text = substitutingMatches(pathPattern, in: value.replacingOccurrences(of: "\\/", with: "/")) { _ in "<redacted-path>" }
        text = substitutingMatches(schemeAddressPattern, in: text) { _ in "<redacted-url>" }
        text = substitutingMatches(bareAddressPattern, in: text) { _ in "<redacted-url>" }
        text = substitutingMatches(quotedFileNamePattern, in: text) { match in "\(match[1])<redacted-file>\(match[2])" }
        return itemIdsAsTokens(text, salt: salt)
    }

    /// Item ids and session ids in text, as `<id:token>`. The token form holds no `item-`, so a second pass
    /// leaves it alone. JSON text stays valid: an id holds no quote, backslash or control character.
    static func itemIdsAsTokens(_ text: String, salt: Data?) -> String {
        substitutingMatches(itemIdPattern, in: text) { match in "<id:\(token(match[0], salt: salt))>" }
    }

    /// A record-time token is hashed again with this export's salt, so an event log written before the salt
    /// existed can't be checked against a guessed title either (#3548). An all-digit run is a number, not a token.
    static func resaltedRecordTokens(_ text: String, salt: Data) -> String {
        substitutingMatches(recordTokenPattern, in: text) { match in
            match[0].contains(where: { $0.isLetter }) ? token(match[0], salt: salt) : match[0]
        }
    }

    /// An event log is JSON the app wrote earlier, so it can't be redacted by key. It is redacted like any other
    /// value, and record-time tokens are salted. The responsiveness line is read off the original.
    static func eventLog(_ json: String, salt: Data) -> String {
        resaltedRecordTokens(redactedValue(json, salt: salt), salt: salt)
    }

    /// Replaces each match; `match[0]` is the whole match, the rest are its capture groups.
    private static func substitutingMatches(_ regex: NSRegularExpression, in text: String, with make: ([String]) -> String) -> String {
        let ns = text as NSString
        var out = ""
        var cursor = 0
        for found in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: cursor, length: found.range.location - cursor))
            let groups = (0..<found.numberOfRanges).map { index -> String in
                let range = found.range(at: index)
                return range.location == NSNotFound ? "" : ns.substring(with: range)
            }
            out += make(groups)
            cursor = found.range.location + found.range.length
        }
        return out + ns.substring(from: cursor)
    }

    /// The export's entries: the live ones without user-content keys, with item ids in keys and values
    /// replaced by tokens (#2850), then the stored Margin entries (a stored entry wins a key clash), both
    /// redacted, then the fixed keys.
    public static func entries(
        live: [String: String],
        stored: [String: String],
        fixed: Fixed,
        salt: Data = newSalt()
    ) -> [String: String] {
        var safe: [String: String] = [:]
        for (key, value) in live where !keyMayContainUserContent(key) {
            safe[itemIdsAsTokens(exportedKey(key, salt: salt), salt: salt)] = redactedValue(exportedValue(forKey: key, value, salt: salt), salt: salt)
        }
        safe.merge(
            Dictionary(stored.map { (itemIdsAsTokens($0.key, salt: salt), redactedValue($0.value, salt: salt)) }) { _, last in last }
        ) { _, stored in stored }
        safe["developerBuild"] = fixed.developerBuild
        safe["developerRecording"] = fixed.developerRecording.map { eventLog($0, salt: salt) }
        safe["playbackEvents"] = fixed.playbackEvents.map { eventLog($0, salt: salt) }
        // Read off the events above, so a live or stored entry can't stand in for it (#2096).
        safe["responsiveness"] = fixed.playbackEvents.map { ResponsivenessSummary(playbackEventsJSON: $0).text }
        safe["schemaVersion"] = schemaVersion
        safe["exportedAt"] = ISO8601DateFormatter().string(from: fixed.exportedAt)
        safe["playbackStatus"] = fixed.playbackStatus
        safe["sessionPhase"] = fixed.sessionPhase
        safe["targetType"] = fixed.targetType ?? "none"
        safe["pendingAIJobs"] = "\(fixed.pendingAIJobs)"
        // Places in the app's own source and counts, so nothing the listener chose; set last so no live entry stands in for it (#4337).
        safe["screenRebuilds"] = fixed.screenRebuilds
        // Source names, UTC days and megabytes, so nothing the listener chose; set last so no live entry stands in for it (#4389).
        safe["diskWritesBySource"] = fixed.diskWritesBySource
        // A count of shows in two or more lists, nothing the listener typed; set last so no live entry stands in for it (#4046).
        safe["lists.showsInTwoOrMore"] = fixed.listsShowsInTwoOrMore.map(String.init)
        return safe
    }

    /// The text of the export file: pretty-printed JSON with the keys in order.
    public static func jsonText(_ entries: [String: String]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }
}
