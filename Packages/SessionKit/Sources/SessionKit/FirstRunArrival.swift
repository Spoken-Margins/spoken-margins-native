import Foundation

/// #5626: something shared to Spoken Margins before its first launch is offered on the pick screen ("You sent this",
/// one card with Play) instead of a banner over the pick. This is the pure part: the share drains report what they do
/// with each handoff, and this says what the arrival shows. The app's `FirstRunArrivalFeed` owns one, and only while
/// the pick claims what arrives.
///
/// Rules (the #5626 Design):
/// - The newest added item is the card. Without one, the newest share still coming in (loading or offline), then the
///   newest failure.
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
        /// Quarantined or refused, in the import's own words.
        case failed(reason: String)

        var isFailure: Bool { if case .failed = self { true } else { false } }
    }

    public struct Card: Equatable, Sendable, Identifiable {
        /// The handoff's payload id, or `item:<id>` for a share that reports only its item (audio, transcripts).
        public let id: String
        public var host: String?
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
        /// When it was listed or reported, then when it was added: the newest wins.
        var order: Int
    }

    private var entries: [String: Entry] = [:]
    private var clock = 0

    public init() {}

    /// The ids a drain pass found waiting, oldest first (the stores list by file date). A failed or offline share
    /// listed again is coming in again.
    public mutating func listed(_ ids: [String]) {
        for id in ids {
            if var entry = entries[id] {
                if entry.card.state != .ready { entry.card.state = .loading }
                entries[id] = entry
            } else {
                entries[id] = Entry(card: Card(id: id, state: .loading), order: tick())
            }
        }
    }

    /// The drain read the handoff: the host (and a page's title) can show while it imports.
    public mutating func reading(_ id: String, host: String?, title: String?) {
        var entry = entries[id] ?? Entry(card: Card(id: id, state: .loading), order: tick())
        if let host, !host.isEmpty { entry.card.host = host }
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { entry.card.title = title }
        entries[id] = entry
    }

    public mutating func added(_ id: String, itemId: String) {
        // Items, not files: a second share of the same item replaces the first card, as the newest.
        for (otherId, other) in entries where otherId != id && other.card.itemId == itemId {
            entries[otherId] = nil
        }
        var entry = entries[id] ?? Entry(card: Card(id: id, state: .loading), order: 0)
        entry.card.itemId = itemId
        entry.card.state = .ready
        entry.order = tick()
        entries[id] = entry
    }

    public mutating func waiting(_ id: String) {
        update(id) { $0.state = .offline }
    }

    public mutating func failed(_ id: String, reason: String) {
        update(id) { $0.state = .failed(reason: reason) }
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
        entries.values.filter { $0.card.state == .ready }.sorted { $0.order > $1.order }.compactMap(\.card.itemId)
    }

    /// For the banner rule: a banner about something the arrival holds (by item id or handoff id) is dropped.
    public func shows(id: String) -> Bool {
        entries[id] != nil || entries.values.contains { $0.card.itemId == id }
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// What the pick shows; nil with nothing to show (the plain pick).
    public var shown: Shown? { shown(accessibilitySize: false) }

    /// At accessibility sizes the rows are dropped and counted instead, so Play stays on the first screen.
    public func shown(accessibilitySize: Bool) -> Shown? {
        let newestFirst = entries.values.sorted { $0.order > $1.order }.map(\.card)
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
            guard case .failed(let reason) = failure.state else { return nil }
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

    private mutating func update(_ id: String, _ change: (inout Card) -> Void) {
        var entry = entries[id] ?? Entry(card: Card(id: id, state: .loading), order: tick())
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
    /// The source line: a web page's host without `www.`; nil for a file.
    public static func sourceLine(sourceURL: String?) -> String? {
        guard let sourceURL, let url = URL(string: sourceURL), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", var host = url.host?.lowercased(), !host.isEmpty
        else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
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

    public static func failedLine(reason: String) -> String {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        return "Couldn't read it: \(trimmed)"
    }

    /// The card as VoiceOver reads it: "You sent this: <title>, <host>, article, 14 minutes."
    public static func accessibilityLabel(heading: String, title: String, source: String?, kind: String, spokenLength: String?) -> String {
        let parts = [title, source, kind.lowercased(), spokenLength].compactMap { $0 }.filter { !$0.isEmpty }
        return "\(heading): \(parts.joined(separator: ", "))."
    }
}
