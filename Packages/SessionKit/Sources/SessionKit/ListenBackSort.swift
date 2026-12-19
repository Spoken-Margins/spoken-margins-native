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
    /// The Margin that went by as playback moved from `fromMs` to `toMs`: the one whose chapter it just left for the
    /// next one, or the last one when the week ends from inside its chapter. A jump of more than one chapter (a scrub,
    /// or the end reached by dragging) lets nothing go: a Margin is let go only when heard to its end or passed with
    /// Next (audit on 6ebb5d4). Nothing before the first reading (`fromMs` nil) goes by.
    public func passedMarginIds(fromMs: Int?, toMs: Int, ended: Bool) -> [String] {
        guard let fromMs, !marginIds.isEmpty, !chapterStartsMs.isEmpty else { return [] }
        let from = marginNumber(atMs: fromMs)
        // Before the first chapter is still the opening, not Margin 1 heard.
        if let first = chapterStartsMs.first, fromMs < first { return [] }
        let to = ended ? marginIds.count + 1 : marginNumber(atMs: toMs)
        guard to == from + 1, from >= 1, from <= marginIds.count else { return [] }
        return [marginIds[from - 1]]
    }

    /// The Margin being heard at `ms`, for Next: it goes by when Next is tapped on it. Nil in the opening lines.
    public func marginIdHeard(atMs ms: Int) -> String? {
        guard let first = chapterStartsMs.first, ms >= first else { return nil }
        let number = marginNumber(atMs: ms)
        return number <= marginIds.count ? marginIds[number - 1] : nil
    }

    /// The week's kept Margins for its end and its note: the ones it plays, in play order, then any kept earlier in the
    /// same week that a remade week left out (it leaves sorted Margins out), oldest first, so a remake never loses
    /// one (audit on 6ebb5d4). `createdAt` gives a kept Margin's date, nil when the Margin is gone.
    public func keptMarginIds(sort: ListenBackSort, createdAt: (String) -> Date?) -> [String] {
        let playing = marginIds.filter(sort.isKept)
        let inWeek = Set(playing)
        var dated: [(id: String, at: Date)] = []
        for id in sort.kept.keys where !inWeek.contains(id) {
            guard let at = createdAt(id), at >= weekStart, at <= weekEnd else { continue }
            dated.append((id, at))
        }
        dated.sort { $0.at == $1.at ? $0.id < $1.id : $0.at < $1.at }
        let earlier = dated.map(\.id)
        return playing + earlier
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
