import Foundation

/// How the listener sorted the week's Margins on a walk (#6353): the ones they kept, and the ones that went by. One
/// action per Margin: Keep. A Margin heard to its end, or passed with Next, without Keep is let go; one not reached yet
/// isn't sorted and comes round in the next week made. Kept in `ListenBackHistory` (a JSON file), so there is no
/// database change and a previous build ignores it. Letting a Margin go changes nothing on its source: it only leaves
/// the week.
public struct ListenBackSort: Codable, Equatable, Sendable {
    /// Margin key (`ListenBackItem.marginKey`) to when it was kept.
    public var kept: [String: Date]
    /// Margin key to when it went by (heard to its end, or passed with Next), kept or not.
    public var passed: [String: Date]

    public init(kept: [String: Date] = [:], passed: [String: Date] = [:]) {
        self.kept = kept
        self.passed = passed
    }

    /// Sorted Margins drop out of a week made later; older entries are dropped after this long.
    public static let keepDays = 14

    public func isKept(_ marginId: String) -> Bool { kept[marginId] != nil }

    /// Every Margin with an answer: kept, or gone by.
    public var sortedIds: Set<String> { Set(kept.keys).union(passed.keys) }

    /// Keep, or take the keep back (a second tap). Taking it back leaves the Margin to be let go once it goes by.
    public mutating func toggleKeep(_ marginId: String, at date: Date) {
        if kept[marginId] != nil { kept[marginId] = nil } else { kept[marginId] = date }
    }

    /// Marks Margins as gone by. Returns whether anything new was marked, so the caller saves only then.
    @discardableResult
    public mutating func pass(_ marginIds: some Sequence<String>, at date: Date) -> Bool {
        var changed = false
        for id in marginIds where passed[id] == nil {
            passed[id] = date
            changed = true
        }
        return changed
    }

    /// Drops answers older than `keepDays`: their Margins are out of any week by then.
    public mutating func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-Double(Self.keepDays) * 86_400)
        kept = kept.filter { $0.value >= cutoff }
        passed = passed.filter { $0.value >= cutoff }
    }

    /// What the end of the week says: "9 heard · 3 kept", or "9 heard · none kept".
    public static func endLine(heard: Int, kept: Int) -> String {
        "\(heard) heard · " + (kept == 0 ? "none kept" : "\(kept) kept")
    }
}

extension ListenBackHistory.Episode {
    /// The Margins gone by at `ms`: every one whose chapter has ended, or all of them once the week has ended.
    public func passedMarginIds(atMs ms: Int, ended: Bool) -> [String] {
        if ended { return marginIds }
        guard !chapterStartsMs.isEmpty else { return [] }
        return Array(marginIds.prefix(max(0, marginNumber(atMs: ms) - 1)))
    }

    /// Where Next goes from `ms`: the next Margin's chapter, or nil on the last one.
    public func nextChapterStartMs(afterMs ms: Int) -> Int? {
        // During the opening lines, Next goes to the first Margin, not past it.
        if let first = chapterStartsMs.first, ms < first { return first }
        let number = marginNumber(atMs: ms)
        return number < chapterStartsMs.count ? chapterStartsMs[number] : nil
    }

    /// The other Margins in the thread of `marginId` (`SimilarMargins`), in play order; empty when it goes with nothing.
    public func similarMates(of marginId: String) -> [String] {
        (similarGroups ?? []).first { $0.contains(marginId) }?.filter { $0 != marginId } ?? []
    }
}
