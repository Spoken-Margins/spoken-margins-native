import Foundation

/// #5626: something shared to Spoken Margins before its first launch is offered on the pick screen ("You sent this",
/// one card with Play) instead of a banner over the pick. This is the pure part: the share drains report what they do
/// with each handoff, and this says what the arrival shows. The app's `FirstRunArrivalFeed` owns one, and only while
/// the pick claims what arrives.
///
/// Rules (the #5626 Design):
/// - The newest added item is the card, newest by handoff file date (a share with no file listed, as audio, by when it
///   was reported). Without one, the newest share still coming in (loading or offline), then the newest failure.
/// - Up to two more shares that aren't failures are rows; the rest are counted ("And 3 more in your Library.").
/// - Beside a card that isn't a failure, failures get no row: one line gives the newest reason.
/// - Items are counted, not files: the same page shared twice is one card.
/// - A share that ends a drain pass with no outcome is dropped, so nothing stays loading.
public struct FirstRunArrival: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// Listed, not yet an item (a link being fetched, a page being read).
        case loading
        /// In the Library as `Card.itemId`.
        case ready
        /// A link kept for the network.
        case offline
        /// Quarantined or refused, in the import's own words. `refusal` is a refusal's banner text (a transcript or audio
        /// it can't take, a private Google Doc), which the card shows as it is; a quarantine has none.
        case failed(reason: String, refusal: String? = nil)

        var isFailure: Bool { if case .failed = self { true } else { false } }
    }

    public struct Card: Equatable, Sendable, Identifiable {
        /// The handoff's payload id, or `item:<id>` for a share that reports only its item (audio, transcripts).
        public let id: String
        /// The source line, as `FirstRunArrivalWords.sourceLine` says it, so it doesn't change when the item is ready.
        public var host: String?
        /// The handoff named something with no source line (a file), so Loading holds no place for one.
        public var isSourceless = false
        /// The page's title from the handoff, before the item exists.
        public var title: String?
        public var itemId: String?
        public var state: State
    }

    /// What the pick shows.
    public struct Shown: Equatable, Sendable {
        public var hero: Card
        public var others: [Card]
        public var moreCount: Int
        /// "1 couldn't come in: <reason>", under the rows, when failures sit beside a card that isn't one.
        public var failureLine: String?
        /// "You sent this" or "You sent these".
        public var heading: String
    }

    private struct Entry: Equatable, Sendable {
        var card: Card
        /// The handoff's file date, else when it was first reported: the newest wins (Design, Several).
        var date: Date
        /// Listing order, for equal dates.
        var order: Int
    }

    private var entries: [String: Entry] = [:]
    private var clock = 0

    public init() {}

    /// The ids a drain pass found waiting, oldest first (the stores list by file date), with each handoff's file date.
    /// A failed or offline share listed again is coming in again.
    public mutating func listed(_ ids: [String], fileDates: [String: Date] = [:], now: Date = Date()) {
        for id in ids {
            if var entry = entries[id] {
                if entry.card.state != .ready { entry.card.state = .loading }
                if let date = fileDates[id] { entry.date = date }
                entries[id] = entry
            } else {
                entries[id] = newEntry(id, date: fileDates[id] ?? now)
            }
        }
    }

    /// The handoffs the launch found waiting before a drain listed them (#6147): Loading cards, so the pick's first frame
    /// is "You sent this" and never the question. Only ids the arrival doesn't know: one a drain already reported keeps
    /// what the drain said. The drains report these same ids, so the card carries on as they come in.
    public mutating func expected(_ ids: [String], fileDates: [String: Date] = [:], now: Date = Date()) {
        for id in ids where entries[id] == nil {
            entries[id] = newEntry(id, date: fileDates[id] ?? now)
        }
    }

    /// The drain read the handoff: the host (and a page's title) can show while it imports. `sourceURL` is the
    /// handoff's link as shared; the host is taken from it as the Ready card's source line is (audit on 4e62015).
    public mutating func reading(_ id: String, sourceURL: String?, title: String?, now: Date = Date()) {
        var entry = entries[id] ?? newEntry(id, date: now)
        if let host = FirstRunArrivalWords.sourceLine(sourceURL: sourceURL) {
            entry.card.host = host
            entry.card.isSourceless = false
        } else if let sourceURL, !sourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            entry.card.isSourceless = true
        }
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { entry.card.title = title }
        entries[id] = entry
    }

    public mutating func added(_ id: String, itemId: String, now: Date = Date()) {
        var entry = entries[id] ?? newEntry(id, date: now)
        // Items, not files: a second share of the same item replaces the first card, dated by the newer share.
        for (otherId, other) in entries where otherId != id && other.card.itemId == itemId {
            entry.date = max(entry.date, other.date)
            entries[otherId] = nil
        }
        entry.card.itemId = itemId
        entry.card.state = .ready
        entries[id] = entry
    }

    public mutating func waiting(_ id: String, now: Date = Date()) {
        update(id, now: now) { $0.state = .offline }
    }

    /// `refusal`: the banner text of a share the import refused; nil for a quarantined one.
    public mutating func failed(_ id: String, reason: String, refusal: String? = nil, now: Date = Date()) {
        update(id, now: now) { $0.state = .failed(reason: reason, refusal: refusal) }
    }

    public mutating func dropped(_ id: String) {
        guard entries[id]?.card.state != .ready else { return }
        entries[id] = nil
    }

    /// The listed ids still loading after a pass that gave them no outcome: dropped, so the card never waits forever.
    public mutating func endPass(listed ids: [String], settled: Set<String>) {
        for id in ids where !settled.contains(id) && entries[id]?.card.state == .loading { dropped(id) }
    }

    /// The items the arrival holds, newest first: kept so a kill before a choice still says they came (#5626).
    public var itemIds: [String] {
        newestFirstEntries.filter { $0.card.state == .ready }.compactMap(\.card.itemId)
    }

    /// For the banner rule: a banner about something the arrival holds (by item id or handoff id) is dropped.
    public func shows(id: String) -> Bool {
        entries[id] != nil || entries.values.contains { $0.card.itemId == id }
    }

    /// When the claim ends with the card having said it (sound, Skip), a banner about only what the card showed is
    /// dropped. One that carries an action the card doesn't offer (the private Google Doc's Show how, whose payload is
    /// deleted, so no Import Inbox entry keeps it) is posted all the same.
    public func dropsBanner(about ids: [String], carriesOwnAction: Bool) -> Bool {
        !carriesOwnAction && !ids.isEmpty && ids.allSatisfy { shows(id: $0) }
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// What the pick shows; nil with nothing to show (the plain pick).
    public var shown: Shown? { shown(accessibilitySize: false) }

    /// At accessibility sizes the rows are dropped and counted instead, so Play stays on the first screen.
    public func shown(accessibilitySize: Bool) -> Shown? {
        let newestFirst = newestFirstEntries.map(\.card)
        let failures = newestFirst.filter { $0.state.isFailure }
        let ready = newestFirst.filter { $0.state == .ready }
        let coming = newestFirst.filter { $0.state == .loading || $0.state == .offline }
        guard let hero = ready.first ?? coming.first ?? failures.first else { return nil }
        if hero.state.isFailure {
            // Only failures: the newest is the card, and the rest have nowhere to show but the Import Inbox.
            return Shown(hero: hero, others: [], moreCount: 0, failureLine: nil,
                         heading: Self.heading(count: failures.count))
        }
        let rest = (ready + coming).filter { $0.id != hero.id }
        let rows = accessibilitySize ? [] : Array(rest.prefix(2))
        let failureLine = failures.first.flatMap { failure -> String? in
            guard case .failed(let reason, _) = failure.state else { return nil }
            return "\(failures.count) couldn't come in: \(reason)"
        }
        return Shown(hero: hero, others: rows, moreCount: rest.count - rows.count, failureLine: failureLine,
                     heading: Self.heading(count: 1 + rest.count))
    }

    public static func heading(count: Int) -> String { count > 1 ? "You sent these" : "You sent this" }

    /// "And 3 more in your Library."
    public static func moreLine(_ count: Int) -> String? {
        count > 0 ? "And \(count) more in your Library." : nil
    }

    private var newestFirstEntries: [Entry] {
        entries.values.sorted { ($0.date, $0.order) > ($1.date, $1.order) }
    }

    private mutating func newEntry(_ id: String, date: Date) -> Entry {
        Entry(card: Card(id: id, state: .loading), date: date, order: tick())
    }

    private mutating func update(_ id: String, now: Date, _ change: (inout Card) -> Void) {
        var entry = entries[id] ?? newEntry(id, date: now)
        change(&entry.card)
        entries[id] = entry
    }

    private mutating func tick() -> Int {
        clock += 1
        return clock
    }
}

/// The card's words (#5626 Design), from what the Library row of the item shows.
public enum FirstRunArrivalWords {
    /// The source line: a web page's host, lowercased, without `www.` or a trailing dot; nil for a file. Shared text
    /// with a link in it says the link's host.
    public static func sourceLine(sourceURL: String?) -> String? {
        guard let sourceURL else { return nil }
        let trimmed = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = [trimmed] + trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        for candidate in candidates {
            guard let url = URL(string: candidate), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", var host = url.host?.lowercased()
            else { continue }
            while host.hasSuffix(".") { host.removeLast() }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            if !host.isEmpty { return host }
        }
        return nil
    }

    /// The Ready card's source line. A page from the share extension keeps its address in the row's source reference,
    /// not its source URL, so both are read; the host the arrival already showed is the last resort, so the line the
    /// Loading card held never disappears at Ready.
    public static func readySourceLine(sourceURL: String?, sourceReference: String?, pendingHost: String?) -> String? {
        sourceLine(sourceURL: sourceURL) ?? sourceLine(sourceURL: sourceReference) ?? pendingHost
    }

    /// "Article · 14 min", as the Library row says the kind and length.
    public static func kindLine(kind: String, length: String?) -> String {
        guard let length, !length.isEmpty else { return kind }
        return "\(kind) · \(length)"
    }

    /// The title before the item exists, or of a page that failed: the page's own title, else "A page from <host>".
    public static func pendingTitle(title: String?, host: String?) -> String? {
        if let title, !title.isEmpty { return title }
        return host.map { "A page from \($0)" }
    }

    public static let offlineLine = "You're offline. It comes in by itself when you're back."

    /// The status line of a card that is offline or failed; nil for one that is loading or ready. A quarantine reads
    /// "Couldn't read it: " and its reason; a refusal reads its banner's own text (Design, Couldn't read it).
    public static func statusLine(for state: FirstRunArrival.State) -> String? {
        switch state {
        case .loading, .ready: return nil
        case .offline: return offlineLine
        case .failed(_, let refusal?): return refusal.trimmingCharacters(in: .whitespacesAndNewlines)
        case .failed(let reason, nil): return "Couldn't read it: \(reason.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
    }

    /// What sits where the card's source line goes.
    public enum SourceSlot: Equatable, Sendable {
        case text(String)
        /// A bar the line's height, while Loading has no host yet, so nothing moves when it arrives.
        case placeholder
        case hidden
    }

    /// `loading`: the card has no Library row yet. `problem`: it is offline or failed, where the title says the host.
    /// `sourceless`: the handoff named a file, which has no source line at Ready either.
    public static func sourceSlot(source: String?, loading: Bool, problem: Bool, sourceless: Bool = false) -> SourceSlot {
        if problem { return .hidden }
        if let source, !source.isEmpty { return .text(source) }
        return loading && !sourceless ? .placeholder : .hidden
    }

    /// The card as VoiceOver reads it: "You sent this: <title>, <host>, article, 14 minutes."
    public static func accessibilityLabel(heading: String, title: String, source: String?, kind: String, spokenLength: String?) -> String {
        let parts = [title, source, kind.lowercased(), spokenLength].compactMap { $0 }.filter { !$0.isEmpty }
        return "\(heading): \(parts.joined(separator: ", "))."
    }
}
