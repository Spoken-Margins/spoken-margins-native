import Foundation

/// A structured list of links a listener (or their own assistant) saves as one JSON file (#3767). Each entry is added
/// as if the link had been pasted or shared, in file order.
///
/// A file is a link list only because its JSON says so: an object whose `schemaVersion` is
/// `spoken-margins.link-list.v1`. A `.txt`, `.md` or `.markdown` file is never read here, whatever it holds, and JSON
/// with any other `schemaVersion` (a Listening Edition, for one) is `.notALinkList`, so it goes the way it always did.
///
/// ```json
/// {
///   "schemaVersion": "spoken-margins.link-list.v1",
///   "title": "Morning brief, November 8",
///   "entries": [
///     { "url": "https://example.com/article", "title": "Optional display title" },
///     { "url": "https://example.com/episode" }
///   ]
/// }
/// ```
///
/// `schemaVersion` and at least one entry with an `https` `url` are required; `title` is optional on the list and on
/// each entry. Unknown fields are ignored, so a later version can add them. One link is a list with one entry.
///
/// An entry may carry `"follow": true` (#4683): the link is a show the listener's assistant suggests following, not an
/// item to add. Only the JSON value `true` counts; `"true"`, `1` and a missing field are not a follow. Consumers split
/// the entries by `Entry.follow`.
///
/// An entry may carry `stops` (#5475): passages of a long item worth hearing, read by `StopLayerReply` into `stopReply`.
/// An entry with `stops` and a `title` may leave out `url`, for an item the listener brought in as a file or as text; it
/// is not an item to add, so it is neither added nor named as skipped. Older builds skip such an entry the same way.
///
/// An entry may carry `"why"` (#6467, format rule 11): one line from the AI on why it chose the entry and what it argues
/// against or adds to the one before. Kept on `Entry.why`; a titled list's collection shows it under the entry's row.
///
/// The list may carry `"followList"` (#5474, format rule 10): the name of a Following collection for its follow
/// entries. Only a JSON string counts, cleaned by `FollowListName.importedName`; anything else, or a list with no follow
/// entries, means no name, and the follows are ordinary suggestions. An older build ignores the field (rule 4), so it
/// reads the same follows as suggestions.
public struct LinkListFile: Equatable, Sendable {
    public static let schemaVersion = "spoken-margins.link-list.v1"
    /// Every version of this format starts with this. A different version under it is a newer (or mistyped) link list.
    public static let schemaFamilyPrefix = "spoken-margins.link-list."
    /// One file holds at most this many entries; more is refused as a whole, so a long list never half arrives.
    public static let maxEntries = 50
    /// A link file bigger than this is refused before it is read into memory.
    public static let maxFileBytes = 1_000_000
    /// One list suggests at most this many shows to follow; more is refused as a whole (#4683).
    public static let maxFollows = 10

    /// What the listener reads when a file or pasted reply is over `maxFileBytes`.
    public static var tooLargeMessage: String {
        "This link list is larger than \(maxFileBytes / 1_000_000) MB. Split it into smaller files."
    }

    public struct Entry: Equatable, Sendable {
        /// The link, trimmed. Always `https` with a host.
        public var url: String
        public var title: String?
        /// True only when the file said `"follow": true`: a show to suggest following, not an item to add.
        public var follow: Bool
        /// The AI's one line on why it chose this entry (#6467, format rule 11), cleaned by `CollectionEntryWhys.cleaned`;
        /// nil when the entry has none.
        public var why: String?

        public init(url: String, title: String? = nil, follow: Bool = false, why: String? = nil) {
            self.url = url
            self.title = title
            self.follow = follow
            self.why = why
        }
    }

    /// An entry the file listed but the app will not add, and why (shown to the listener).
    public struct SkippedEntry: Equatable, Sendable {
        /// Position in the file's `entries`, from 1.
        public var position: Int
        /// What the entry said, trimmed and cut short, or nil when it had no `url` text.
        public var text: String?
        public var reason: String
        /// The entry said `"follow": true`, so it was a show to follow that can't be used (#5474: a named collection
        /// lists it as one it couldn't use).
        public var follow: Bool

        public init(position: Int, text: String?, reason: String, follow: Bool = false) {
            self.position = position
            self.text = text
            self.reason = reason
            self.follow = follow
        }
    }

    public var title: String?
    /// The links to add, in playing order. A link listed twice is here once, at its first place.
    public var entries: [Entry]
    public var skipped: [SkippedEntry]
    /// The stops the list's entries carried, with the list's `by` and `madeBy`, or nil when no entry had any (#5475).
    public var stopReply: StopLayerReply?
    /// The name of the Following collection the follow entries go in (#5474), cleaned; nil when the list names none or
    /// has no follow entries.
    public var followList: String?
    /// The exact JSON object this list was read from, set by `recognize` (#6189). A route that saves the list to read it
    /// again later (the Shortcuts handoff folder) writes these bytes, so the stops, `by`, `followList` and any field a
    /// later version adds survive the trip. Nil for a list built in code. Not part of `==`: two lists that read the
    /// same are the same list, whatever spacing or key order their files had.
    public internal(set) var sourceJSON: Data?
    /// The list's `by`, cleaned as the stops' is (`StopLayerReply.cleanedBy`): who wrote the entries' `why` lines (#6467).
    /// Not part of `==`, like `sourceJSON`: the stops keep their own `by` on `stopReply`.
    public var by: String?

    public init(
        title: String? = nil,
        entries: [Entry],
        skipped: [SkippedEntry] = [],
        stopReply: StopLayerReply? = nil,
        followList: String? = nil
    ) {
        self.title = title
        self.entries = entries
        self.skipped = skipped
        self.stopReply = stopReply
        self.followList = followList
    }

    public static func == (lhs: LinkListFile, rhs: LinkListFile) -> Bool {
        lhs.title == rhs.title && lhs.entries == rhs.entries && lhs.skipped == rhs.skipped
            && lhs.stopReply == rhs.stopReply && lhs.followList == rhs.followList
    }

    public enum Recognition: Equatable, Sendable {
        /// Not this format: not a JSON object, no `schemaVersion` text, or another format's `schemaVersion`.
        case notALinkList
        case linkList(LinkListFile)
        /// It says it is a link list, but this build can't take it. The message is for the listener.
        case rejected(String)
    }

    /// Decides what `data` is. It never throws and never looks at file names or at URLs in the content.
    public static func recognize(_ data: Data) -> Recognition {
        guard data.count <= maxFileBytes else {
            // Too large to be worth parsing; only say so if it announces itself near the top.
            return data.prefix(512).range(of: Data(schemaFamilyPrefix.utf8)) == nil
                ? .notALinkList
                : .rejected(tooLargeMessage)
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = object["schemaVersion"] as? String else { return .notALinkList }
        guard version.hasPrefix(schemaFamilyPrefix) else { return .notALinkList }
        guard version == schemaVersion else {
            return .rejected("This link list is version \"\(version)\", which this app can't read. Update Spoken Margins, or ask your assistant for a \"\(schemaVersion)\" list.")
        }
        guard let rawEntries = object["entries"] as? [Any], !rawEntries.isEmpty else {
            return .rejected("This link list has no entries. Add at least one with an https \"url\".")
        }
        guard rawEntries.count <= maxEntries else {
            return .rejected("This link list has \(rawEntries.count) links; one file may hold at most \(maxEntries). Split it into smaller files.")
        }
        // The follow flags come from a second, strict read of the same bytes. If it doesn't line up with the first
        // (the same key twice, say), refuse the list instead of quietly treating every follow as an item.
        guard let follows = followFlags(in: data), follows.count == rawEntries.count,
              zip(follows, rawEntries).allSatisfy({ $0.url == ($1 as? [String: Any])?["url"] as? String }) else {
            return .rejected(unreadableMessage)
        }
        var entries: [Entry] = []
        var skipped: [SkippedEntry] = []
        var seen = Set<String>()
        for (index, raw) in rawEntries.enumerated() {
            let position = index + 1
            let fields = raw as? [String: Any]
            let rawURL = (fields?["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let rawURL, !rawURL.isEmpty else {
                // A brought-in item's stops (#5475): no link to add, and nothing wrong with the entry.
                if fields?["stops"] is [Any], cleanTitle(fields?["title"]) != nil { continue }
                skipped.append(SkippedEntry(position: position, text: nil, reason: "has no \"url\"", follow: follows[index].follow))
                continue
            }
            guard isHTTPSLink(rawURL) else {
                skipped.append(SkippedEntry(position: position, text: shortened(rawURL), reason: "is not an https link", follow: follows[index].follow))
                continue
            }
            guard seen.insert(rawURL).inserted else { continue }
            let why = follows[index].follow ? nil : CollectionEntryWhys.cleaned(fields?["why"])
            entries.append(Entry(url: rawURL, title: cleanTitle(fields?["title"]), follow: follows[index].follow, why: why))
        }
        let stopReply = StopLayerReply.read(object: object, rawEntries: rawEntries)
        guard !entries.isEmpty || (stopReply?.entries.contains { $0.url == nil && $0.title != nil } ?? false) else {
            return .rejected("This link list has no https links, so nothing was added. Every \"url\" must start with https://.")
        }
        guard entries.lazy.filter(\.follow).count <= maxFollows else {
            return .rejected("This list suggests more than \(maxFollows) shows to follow. Ask for \(maxFollows) or fewer.")
        }
        let followList = entries.contains(where: \.follow)
            ? (object["followList"] as? String).flatMap(FollowListName.importedName)
            : nil
        var list = LinkListFile(
            title: cleanTitle(object["title"]),
            entries: entries,
            skipped: skipped,
            stopReply: stopReply,
            followList: followList
        )
        list.sourceJSON = data
        list.by = StopLayerReply.cleanedBy(object["by"])
        return .linkList(list)
    }

    /// Whether each raw entry said `"follow": true`, by position. Read with `JSONDecoder`, which tells the JSON
    /// boolean `true` from the number `1` and the string `"true"` the same way on every platform;
    /// `JSONSerialization` bridges them differently on Linux and Apple platforms.
    private static func followFlags(in data: Data) -> [(url: String?, follow: Bool)]? {
        struct Flags: Decodable {
            let entries: [Flag]
        }
        struct Flag: Decodable {
            enum Keys: String, CodingKey { case url, follow }
            let url: String?
            let follow: Bool
            init(from decoder: Decoder) throws {
                let container = try? decoder.container(keyedBy: Keys.self)
                url = (try? container?.decode(String.self, forKey: .url)) ?? nil
                follow = (try? container?.decode(Bool.self, forKey: .follow)) ?? false
            }
        }
        return (try? JSONDecoder().decode(Flags.self, from: data))?.entries.map { ($0.url, $0.follow) }
    }

    static let unreadableMessage = "This link list couldn't be read. Check that it is valid JSON with one \"entries\" list."

    /// One line for the listener about what a list did not bring in, or nil when it all came in.
    public static func skippedNote(_ skipped: [SkippedEntry]) -> String? {
        guard !skipped.isEmpty else { return nil }
        let parts = skipped.prefix(3).map { entry -> String in
            guard let text = entry.text else { return "Entry \(entry.position) \(entry.reason)" }
            return "\(text) \(entry.reason)"
        }
        let more = skipped.count > 3 ? " and \(skipped.count - 3) more" : ""
        return "Skipped: " + parts.joined(separator: "; ") + more + "."
    }

    private static func isHTTPSLink(_ text: String) -> Bool {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https" else { return false }
        return !(url.host ?? "").isEmpty
    }

    private static func cleanTitle(_ value: Any?) -> String? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    private static func shortened(_ text: String) -> String {
        text.count > 60 ? String(text.prefix(57)) + "..." : text
    }
}
