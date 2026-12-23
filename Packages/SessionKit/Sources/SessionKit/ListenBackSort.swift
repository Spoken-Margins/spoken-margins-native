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

    /// How far playing could have moved the playhead in `elapsed` seconds since the last reading, for
    /// `Episode.passedMarginIds`: the time at the speed it plays, when it was playing, plus room for a reading that comes
    /// late. A drag or a skip moves it further. Readings come about once a second while playing; when they come further
    /// apart (in the background), the allowance grows with them, so a Margin heard through still goes by.
    public static func playableMs(elapsed: TimeInterval, wasPlaying: Bool, rate: Double) -> Int {
        let slackMs = 1_500
        guard wasPlaying, elapsed > 0, elapsed.isFinite else { return slackMs }
        return Int(elapsed * 1_000 * max(rate, 1)) + slackMs
    }
}

extension ListenBackHistory.Episode {
    /// The Margins that went by as playback moved from `fromMs` to `toMs`: the ones whose chapters it left by playing
    /// through them, or the last one when the week ends from inside its chapter. `playableMs` is how far playing could have
    /// moved the playhead since `fromMs` (`ListenBackSort.playableMs`); a move further than that is a drag or a skip, and
    /// lets nothing go, even into the very next Margin (audits on 6ebb5d4 and c43fab8): a Margin is let go only when
    /// heard to its end or passed with Next. Nothing before the first reading (`fromMs` nil) goes by.
    public func passedMarginIds(fromMs: Int?, toMs: Int, ended: Bool, playableMs: Int) -> [String] {
        guard let fromMs, !marginIds.isEmpty, !chapterStartsMs.isEmpty else { return [] }
        // Before the first chapter is still the opening, not Margin 1 heard.
        if let first = chapterStartsMs.first, fromMs < first { return [] }
        let from = marginNumber(atMs: fromMs)
        let to = ended ? marginIds.count + 1 : marginNumber(atMs: toMs)
        let moved = (ended ? max(toMs, durationMs) : toMs) - fromMs
        guard to > from, from >= 1, from <= marginIds.count, moved >= 0, moved <= playableMs else { return [] }
        return Array(marginIds[(from - 1)..<min(to - 1, marginIds.count)])
    }

    /// The Margin being heard at `ms`, for Next: it goes by when Next is tapped on it. Nil in the opening lines.
    public func marginIdHeard(atMs ms: Int) -> String? {
        guard let first = chapterStartsMs.first, ms >= first else { return nil }
        let number = marginNumber(atMs: ms)
        return number <= marginIds.count ? marginIds[number - 1] : nil
    }

    /// The week's kept Margins for its end and its note: the ones it plays, in play order, then the ones kept earlier on
    /// this walk that a remake left out (`carriedKeptMarginIds`), oldest first, so a remake never loses one (audit on
    /// 6ebb5d4). Keeps from an earlier walk heard to its end are not this walk's (audit on c43fab8). `createdAt` gives a
    /// kept Margin's date, nil when the Margin is gone.
    public func keptMarginIds(sort: ListenBackSort, createdAt: (String) -> Date?) -> [String] {
        let playing = marginIds.filter(sort.isKept)
        let inWeek = Set(playing)
        var dated: [(id: String, at: Date)] = []
        for id in Set(carriedKeptMarginIds ?? []) where !inWeek.contains(id) && sort.isKept(id) {
            guard let at = createdAt(id) else { continue }
            dated.append((id, at))
        }
        dated.sort { $0.at == $1.at ? $0.id < $1.id : $0.at < $1.at }
        return playing + dated.map(\.id)
    }

    /// What a week made to replace `previous` carries as kept (`carriedKeptMarginIds`): everything kept on its walk, when
    /// that walk wasn't heard to its end; nil when it was, or there was none, so a new walk starts with nothing kept.
    public static func keptCarried(replacing previous: ListenBackHistory.Episode?, sort: ListenBackSort?) -> [String]? {
        guard let previous, previous.heardAt == nil, let sort else { return nil }
        var carried: [String] = []
        for id in (previous.carriedKeptMarginIds ?? []) + previous.marginIds where sort.isKept(id) && !carried.contains(id) {
            carried.append(id)
        }
        return carried.isEmpty ? nil : carried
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
