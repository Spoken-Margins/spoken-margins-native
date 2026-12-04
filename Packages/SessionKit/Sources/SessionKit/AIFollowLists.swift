import Foundation

/// Named collections of shows the listener's own AI made, waiting for the listener to choose which to follow (#5474,
/// Design 2026-11-29 sections 2d to 2f). A reply whose list carries `"followList"` lands here instead of in
/// `AIFollowSuggestions`; Following shows one row per waiting collection, and the follow preview opens it. Nothing is
/// followed until the listener taps Follow there.
///
/// Kept in `UserDefaults` under `defaultsKey` as JSON, so no database changes and the previous build opens the same
/// database. At most `maxWaiting` collections wait, oldest dropped first. A collection with the same key, or the same name
/// (`FollowListName.sameName`), replaces the one waiting.
public final class AIFollowLists: @unchecked Sendable {
    public static let defaultsKey = "aiFollowListsV1"
    public static let maxWaiting = 5

    /// One show in a waiting collection.
    public struct Show: Codable, Equatable, Sendable {
        /// The feed link as the list wrote it.
        public var url: String
        /// The entry's title: the show's name in the preview until it is followed. Nil when the entry had none.
        public var title: String?

        public init(url: String, title: String? = nil) {
            self.url = url
            self.title = title
        }
    }

    /// A follow entry the app can't use (not https, no link), with why, shown as a row the preview couldn't use.
    public struct Skipped: Codable, Equatable, Sendable {
        public var text: String?
        public var reason: String

        public init(text: String?, reason: String) {
            self.text = text
            self.reason = reason
        }

        /// The line the preview's unusable section names: "http://example.com/feed is not an https link".
        public var line: String {
            guard let text else { return "An entry \(reason)" }
            return "\(text) \(reason)"
        }
    }

    public struct WaitingList: Codable, Equatable, Sendable, Identifiable {
        /// The arrival's key (`LinkListArrivalPlan.key`).
        public var key: String
        /// The collection's name, as `FollowListName.importedName` cleaned it.
        public var name: String
        /// Every follow entry, in the list's order, already-followed shows included so they can join the collection.
        public var shows: [Show]
        public var skipped: [Skipped]
        public var arrivedAt: Date

        public var id: String { key }

        public init(key: String, name: String, shows: [Show], skipped: [Skipped] = [], arrivedAt: Date) {
            self.key = key
            self.name = name
            self.shows = shows
            self.skipped = skipped
            self.arrivedAt = arrivedAt
        }

        /// The waiting collection a list makes, or nil when it names none or has no follow entries.
        public static func make(list: LinkListFile, key: String, arrivedAt: Date) -> WaitingList? {
            guard let name = list.followList else { return nil }
            let shows = list.entries.filter(\.follow).map { Show(url: $0.url, title: $0.title) }
            guard !shows.isEmpty else { return nil }
            let skipped = list.skipped.filter(\.follow).map { Skipped(text: $0.text, reason: $0.reason) }
            return WaitingList(key: key, name: name, shows: shows, skipped: skipped, arrivedAt: arrivedAt)
        }

        /// The feed links, for the follow preview.
        public var feedLinks: [String] { shows.map(\.url) }
    }

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Every waiting collection, newest first.
    public func all() -> [WaitingList] {
        lock.withLock { read() }
    }

    public func list(key: String) -> WaitingList? {
        all().first { $0.key == key }
    }

    /// Stores a collection. One with the same key or the same name is replaced; past `maxWaiting` the oldest goes.
    /// Returns whether anything changed (the same collection pasted twice changes nothing but its time).
    @discardableResult
    public func merge(_ list: WaitingList) -> Bool {
        lock.withLock {
            let records = read()
            let others = records.filter { $0.key != list.key && !FollowListName.sameName($0.name, list.name) }
            let replaced = records.first { $0.key == list.key }
            write(Self.trimmed([list] + others))
            return replaced.map { $0.shows != list.shows || $0.skipped != list.skipped || $0.name != list.name } ?? true
        }
    }

    /// Takes one collection out (Dismiss, Undo of its arrival) and returns it, for `restore`.
    @discardableResult
    public func remove(key: String) -> WaitingList? {
        lock.withLock {
            var records = read()
            guard let index = records.firstIndex(where: { $0.key == key }) else { return nil }
            let removed = records.remove(at: index)
            write(records)
            return removed
        }
    }

    /// Puts back a collection `remove` returned. A newer one of the same name that arrived in between wins.
    public func restore(_ list: WaitingList) {
        lock.withLock {
            let records = read()
            guard !records.contains(where: { $0.key == list.key || FollowListName.sameName($0.name, list.name) }) else { return }
            write(Self.trimmed(records + [list]))
        }
    }

    /// After the follow preview closed (Design 2e): the collection leaves when at least one show ended up followed, or
    /// when the collection was saved with shows already followed. It keeps waiting, unchanged, when every follow failed or
    /// the listener cancelled. Returns whether it left.
    @discardableResult
    public func settle(key: String, followedAny: Bool, savedList: Bool) -> Bool {
        guard followedAny || savedList else { return false }
        return remove(key: key) != nil
    }

    // MARK: Storage

    /// Newest first (by `arrivedAt`, a stable sort), at most `maxWaiting`.
    private static func trimmed(_ records: [WaitingList]) -> [WaitingList] {
        let ordered = records.enumerated()
            .sorted { ($0.element.arrivedAt, -$0.offset) > ($1.element.arrivedAt, -$1.offset) }
            .map(\.element)
        return Array(ordered.prefix(maxWaiting))
    }

    private func read() -> [WaitingList] {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Data this build can't read is treated as empty, and is overwritten by the next write.
        return (try? decoder.decode([WaitingList].self, from: data)) ?? []
    }

    private func write(_ records: [WaitingList]) {
        if records.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(records) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

/// Following's row for one waiting collection (#5474, Design 2f and 2026-12-03 "Following waiting row").
public enum AIFollowListRow {
    public static let symbol = "text.bubble"
    public static let accessibilityHint = "Opens the shows so you can choose which to follow."

    /// "From your AI · 6 shows to choose from".
    public static func detail(_ list: AIFollowLists.WaitingList) -> String {
        "From your AI · \(showCount(list.shows.count)) to choose from"
    }

    /// "Space news, from your AI, 6 shows to choose from".
    public static func accessibilityLabel(_ list: AIFollowLists.WaitingList) -> String {
        "\(list.name), from your AI, \(showCount(list.shows.count)) to choose from"
    }

    public static func identifier(_ list: AIFollowLists.WaitingList) -> String { "sources.aiList.\(list.key)" }

    static func showCount(_ count: Int) -> String { count == 1 ? "1 show" : "\(count) shows" }
}
