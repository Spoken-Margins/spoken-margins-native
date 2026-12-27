#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// What the app does with a link list that has reached it, decided before anything is added (#4683, Design section 2f).
///
/// Four entries lead to one arrival: the Quick Folder (on its own, or tapped), Paste & go, and the handoff folder. Each
/// builds this plan from the list it found and then runs the same steps, so one list gets the same key, the same links
/// to add, the same shows to suggest and the same banner whichever way it came (the #4097 lesson). Pure: no store,
/// no network, no UI; the app runs the plan and the rules are tested here.
public struct LinkListArrivalPlan: Equatable, Sendable {
    /// Where the list came from. The plan is the same for every route; the route only decides what the app does around it.
    public enum Route: String, CaseIterable, Sendable {
        case quickFolderAutomatic
        case quickFolderTapped
        case pasteAndGo
        case handoffFolder
    }

    public enum Attempt: Equatable, Sendable {
        /// Online (or not known to be offline): add the links.
        case attempt
        /// Offline: add nothing and count no try. The list is kept, or the listener is asked to paste it again.
        case waitOffline
    }

    /// The made-up path an arrival uses where a file's path would go, so the same list is one collection whichever way
    /// it arrives and whatever the file is called.
    public static let keyPrefix = "linklist:"

    /// `linklist:` plus the lowercase hex SHA-256 of the list.
    public let key: String
    /// The list's title, or nil for an untitled list. A titled list becomes a collection; an untitled one, loose items.
    public let title: String?
    /// The entries to add as items, in the list's order. Follow entries are not here.
    public let links: [LinkListFile.Entry]
    /// The feed links to suggest following, in the list's order, minus the shows already followed. Empty when the list
    /// names a collection for them (`followList`): those wait as one named collection instead (#5474).
    public let followURLs: [String]
    /// The named collection the list's follow entries make (#5474, Design 2d), or nil when it names none.
    public let followList: AIFollowLists.WaitingList?
    /// Entries the list had that the app will not take (not https, no link).
    public let skipped: [LinkListFile.SkippedEntry]
    public let attempt: Attempt
    /// The list's `by`: who wrote its entries' `why` lines (#6467). Carried to `itemList` so the collection names them.
    public var by: String?

    public var isTitled: Bool { title != nil }
    public var hasLinks: Bool { !links.isEmpty }

    /// The list narrowed to what is added as items, in the form the importers take.
    public var itemList: LinkListFile {
        var list = LinkListFile(title: title, entries: links, skipped: skipped)
        list.by = by
        return list
    }

    /// - Parameters:
    ///   - followedFeedKeys: `FeedURLKey`s of the shows the listener already follows; a follow entry for one is dropped.
    ///   - isOffline: `ConnectivityProviding.isOffline`.
    public static func make(
        list: LinkListFile, followedFeedKeys: Set<String> = [], isOffline: Bool, now: Date = Date()
    ) -> LinkListArrivalPlan {
        let title = list.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = key(for: list)
        // A named collection keeps every follow entry, already-followed ones included, so they can join the collection.
        let followList = AIFollowLists.WaitingList.make(list: list, key: key, arrivedAt: now)
        let followURLs = followList != nil ? [] : list.entries.filter(\.follow).map(\.url).filter { url in
            guard let feedKey = FeedURLKey.make(url) else { return true }
            return !followedFeedKeys.contains(feedKey)
        }
        return LinkListArrivalPlan(
            key: key,
            title: (title?.isEmpty ?? true) ? nil : title,
            links: list.entries.filter { !$0.follow },
            followURLs: followURLs,
            followList: followList,
            skipped: list.skipped,
            attempt: isOffline ? .waitOffline : .attempt,
            by: list.by)
    }

    /// `linklist:` plus the lowercase hex SHA-256 of the list's title (or nothing) and each entry's link, joined by
    /// newlines, in file order. A list saved under the same name each day with new links is a new key, so a new collection.
    /// A list that names a Following collection adds the line `followList:<name>` after the last link (#5474), so lists
    /// without one hash exactly as before.
    public static func key(for list: LinkListFile) -> String {
        var lines = [list.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""] + list.entries.map(\.url)
        if let name = list.followList { lines.append("followList:\(name)") }
        let text = lines.joined(separator: "\n")
        let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        return keyPrefix + digest
    }

    // MARK: - Pasted text

    /// What Paste & go makes of copied text before it looks at links.
    public enum PastedText: Equatable, Sendable {
        /// No link list marker: ordinary text or a link, which goes the way it always did.
        case notALinkList
        /// The marker is there: read it as a reply from the listener's AI.
        case mightBeLinkList
        /// The prompt the app itself gives the listener to copy into their AI. It holds the marker and an example list
        /// with example.com links, and must never be added as a brief.
        case assistantPrompt
        /// No marker, but the text names `"entries"`: read it off the main actor, because a JSON list without its
        /// format line is refused rather than added as words to read aloud (#5472). Text that isn't one goes the old way.
        case mightBeUnmarkedList
        /// The text names the rules format from the listener's AI (#4050): read it as a rules reply, off the main actor.
        /// Checked before the link list marker.
        case aiRules
    }

    public static let assistantPromptMessage =
        "That's the prompt for your AI. Paste it into a chat with your AI, then copy its reply and paste that here."

    public static func classifyPaste(_ text: String) -> PastedText {
        if AIRulesReply.mightContain(text) { return .aiRules }
        guard LinkListText.mightContain(text) else {
            return LinkListText.mightBeUnmarkedList(text) ? .mightBeUnmarkedList : .notALinkList
        }
        return AssistantSetupPrompt.isPrompt(text) ? .assistantPrompt : .mightBeLinkList
    }

    // MARK: - What the listener is told

    public struct Banner: Equatable, Sendable {
        public var message: String
        public var kind: LibraryCollectionImport.Summary.Kind
        /// Whether the banner carries an Undo for the items this arrival made.
        public var offersUndo: Bool
        /// The waiting collection a Review button opens (#5474), when the banner carries one instead of Undo.
        public var reviewKey: String? = nil
        /// The waiting collection `message` names, when it names one: the banner cuts a long name inside the sentence (#7061).
        public var title: String? = nil
    }

    /// The banner for one arrival.
    /// - Parameters:
    ///   - base: the line the import itself gives (`LibraryCollectionImport.summary` for a titled list, the loose-items
    ///     line for an untitled one), or nil when the list had no links to add (only follow entries).
    ///   - suggested: how many shows went to the suggestions.
    ///   - madeItems: whether the arrival made at least one new item.
    ///   - collectionIsNew: for a titled list, whether the collection is new.
    ///   - mentionsFollowing: whether Following can show the suggestions yet (it can from the suggestions row on).
    public static func banner(
        base: LibraryCollectionImport.Summary?,
        suggested: Int,
        madeItems: Bool,
        isTitled: Bool,
        collectionIsNew: Bool,
        mentionsFollowing: Bool
    ) -> Banner {
        let offersUndo = madeItems && (!isTitled || collectionIsNew)
        guard let base else {
            guard suggested > 0 else {
                return Banner(message: "Those shows are already in Following.", kind: .success, offersUndo: false)
            }
            let tail = mentionsFollowing ? " They're at the top of Following." : ""
            return Banner(message: "Your AI suggested \(shows(suggested)).\(tail)", kind: .success, offersUndo: false)
        }
        var message = base.message
        if suggested > 0, mentionsFollowing {
            message += " \(shows(suggested)) to review in Following."
        }
        return Banner(message: message, kind: base.kind, offersUndo: offersUndo)
    }

    // MARK: - Stops beside the rest of a pick (#5475)

    /// One banner for a Files pick that said something of its own (made a collection, shows waiting in Following) and
    /// carried stops too: its line, then the stops line, so neither replaces the other. Stops that failed beside a line
    /// that went fine make a warning.
    public static func withStops(
        _ said: LibraryCollectionImport.Summary?, stops: LibraryCollectionImport.Summary?
    ) -> LibraryCollectionImport.Summary? {
        guard let stops else { return said }
        guard let said else { return stops }
        let kind: LibraryCollectionImport.Summary.Kind
        switch (said.kind, stops.kind) {
        case (.success, .success): kind = .success
        case (.failure, .failure): kind = .failure
        default: kind = .warning
        }
        return LibraryCollectionImport.Summary(message: said.message + " " + stops.message, kind: kind)
    }

    /// The Files route's line for untitled lists: "Added N links from your list." when links went in, else the follows
    /// line when the lists held shows to follow and nothing failed; then the stops lines. Empty when there is nothing to
    /// say (a reply for one item opened Find the good parts instead).
    public static func filesPickLine(added: Int, followsLine: String?, stopLines: [String], hasProblems: Bool) -> String {
        let lead = added > 0 ? "Added \(added) \(added == 1 ? "link" : "links") from your list."
            : (hasProblems ? nil : followsLine)
        return ([lead].compactMap { $0 } + stopLines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: - A named collection from the listener's AI (#5474, Design 2d)

    /// "Your AI made a collection: “Space news”, 6 shows. It's waiting in Following."
    public static func waitingCollectionMessage(_ list: AIFollowLists.WaitingList) -> String {
        "Your AI made a collection: \u{201C}\(list.name)\u{201D}, \(shows(list.shows.count)). It's waiting in Following."
    }

    /// The banner for an arrival whose follow entries wait as a named collection. With items too, the items' own banner
    /// (and its Undo) gets " “Space news” is waiting in Following." after it; follows alone get the waiting line and a
    /// Review button.
    public static func banner(waiting list: AIFollowLists.WaitingList, itemsBanner: Banner?) -> Banner {
        guard var banner = itemsBanner else {
            return Banner(message: waitingCollectionMessage(list), kind: .success, offersUndo: false, reviewKey: list.key, title: list.name)
        }
        banner.message += " \u{201C}\(list.name)\u{201D} is waiting in Following."
        banner.title = list.name
        return banner
    }

    private static func shows(_ count: Int) -> String { count == 1 ? "1 show" : "\(count) shows" }

    public static let nothingAddedMessage = "Nothing was added from that list."

    /// Your AI's Last list line for a list whose links couldn't be saved (the import said why itself). It names the shows
    /// the list still suggested, so it can't say nothing happened while Following shows them (#5472).
    public static func failedImportSummary(suggested: Int) -> String {
        suggested > 0 ? "\(nothingAddedMessage) \(shows(suggested)) to review in Following." : nothingAddedMessage
    }

    // MARK: - Undo

    /// The items Undo moves to Recently Deleted: those the import reported as added that were not in the Library just
    /// before the arrival, minus the item now playing, each once and in the order they were added. An item that was
    /// already there keeps its progress and its Margins.
    public static func undoItemIDs(added: [String], libraryBefore: Set<String>, playing: String?) -> [String] {
        var seen = Set<String>()
        return added.filter { id in
            !libraryBefore.contains(id) && id != playing && seen.insert(id).inserted
        }
    }

    // MARK: - Retry

    public enum Settlement: Equatable, Sendable {
        /// Every link landed (or was already there): the list is done and leaves the Quick Add list.
        case done
        /// A link failed while online and the list has tries left: it is tried again at the next refresh.
        case retryLater
        /// The list failed `LinkListRetryLedger.maxTries` times: it stays in Quick Add for a tap, as before.
        case stayForTap
    }

    /// - Parameters:
    ///   - allLanded: no link failed. Entries the list itself got wrong (not https) never land and don't count.
    ///   - triesAfterThisAttempt: the ledger's count after this attempt, counted only when it failed online.
    public static func settlement(allLanded: Bool, triesAfterThisAttempt: Int) -> Settlement {
        if allLanded { return .done }
        return triesAfterThisAttempt >= LinkListRetryLedger.maxTries ? .stayForTap : .retryLater
    }

    // MARK: - The handoff folder (#4683 PR 3b, Design section 2g)

    /// What happens to a saved handoff file once the drain has dealt with it.
    public enum HandoffSettlement: Equatable, Sendable {
        /// The file leaves the folder: every link landed, it failed its third try (the arrival's banner is the last
        /// word), or it could not be read at all.
        case remove
        /// The file stays for the next foreground: the phone was offline or another import was running (nothing was
        /// tried, nothing is counted), or a link failed online and tries are left.
        case keep
    }

    /// - Parameters:
    ///   - attempted: the arrival tried the links. False when the phone was offline or another import was running.
    ///   - allLanded: no link failed.
    ///   - triesAfterThisAttempt: the ledger's count after this attempt, counted only when it failed online.
    public static func handoffSettlement(attempted: Bool, allLanded: Bool, triesAfterThisAttempt: Int) -> HandoffSettlement {
        guard attempted else { return .keep }
        if allLanded { return .remove }
        return triesAfterThisAttempt >= LinkListRetryLedger.maxTries ? .remove : .keep
    }

    /// The banner for a saved file that can't be read as a list (it is removed at once, so it is told only once).
    public static let unreadableHandoffMessage = "A saved link list couldn't be read, so nothing was added from it."
}

/// The last link list the app tried to add, kept in `UserDefaults` so the Your AI screen can say when and what arrived and
/// how it went, and so it survives a relaunch (#4683, Design section 2f, item 9). Since #5472 it is saved on every
/// attempted arrival, a failure or an "already in your Library" included, with that arrival's banner line as `summary`.
public struct LinkListArrivalRecord: Codable, Equatable, Sendable {
    public static let defaultsKey = "lastLinkListArrivalV1"

    /// The list's title, nil for an untitled list.
    public var title: String?
    public var date: Date
    /// The arrival's banner message, word for word, or nil (a record written by a build before #5472). Optional, so a
    /// build without the field reads the record and ignores it, and nothing is migrated.
    public var summary: String?
    /// The line that replaces `summary` once the run of the app that wrote it has ended, or nil (#6373). A pasted reply's
    /// "ready to add" holds only while its Preview can still be on screen; iOS can end the app with the Preview up, and no
    /// Preview comes back after a relaunch, so a later run reads "Not added". Optional, like `summary`.
    public var untilRunEnds: RunLine?

    /// `summary` stands while `run` is this run of the app; after that, `afterward` does.
    public struct RunLine: Codable, Equatable, Sendable {
        public var run: String
        public var afterward: String
    }

    /// This run of the app, new at each launch.
    public static let thisRun = UUID().uuidString

    public init(title: String?, date: Date, summary: String? = nil, ifThisRunEnds: String? = nil) {
        self.title = title
        self.date = date
        self.summary = summary
        untilRunEnds = ifThisRunEnds.map { RunLine(run: Self.thisRun, afterward: $0) }
    }

    /// The result line under "Last list", or nil when there is none to show. `run` is this run of the app outside tests.
    public static func resultLine(_ record: LinkListArrivalRecord?, run: String = thisRun) -> String? {
        let line = record?.untilRunEnds.flatMap { $0.run == run ? nil : $0.afterward } ?? record?.summary
        guard let summary = line?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty else { return nil }
        return summary
    }

    public static func load(from defaults: UserDefaults = .standard) -> LinkListArrivalRecord? {
        defaults.data(forKey: defaultsKey).flatMap(decode)
    }

    /// The record stored as `data`, or nil. Data this build can't read counts as no record, and the next arrival
    /// overwrites it. The Your AI screen reads the stored bytes itself (through `@AppStorage`, so it updates while open).
    public static func decode(_ data: Data) -> LinkListArrivalRecord? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(LinkListArrivalRecord.self, from: data)
    }

    /// What the Your AI screen's "Last list" row shows when nothing has arrived.
    public static let noneYet = "None yet"

    /// The "Last list" value (#4683, Design 2b): "None yet", "“Morning brief, November 23” · Today, 6:02 AM", or
    /// "Untitled list · Today, 6:02 AM". `when` writes the time in the phone's own style. A title that is only spaces
    /// counts as untitled.
    public static func lastListValue(_ record: LinkListArrivalRecord?, when: (Date) -> String) -> String {
        guard let record else { return noneYet }
        let title = record.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = title.isEmpty ? "Untitled list" : "\u{201C}\(title)\u{201D}"
        return "\(name) · \(when(record.date))"
    }

    public func save(to defaults: UserDefaults = .standard) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
