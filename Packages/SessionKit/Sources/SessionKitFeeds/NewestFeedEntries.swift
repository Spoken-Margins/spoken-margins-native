import Foundation

/// The entries a feed parse keeps once a feed holds more than the entry limit (#6464).
///
/// Keeping the first entries in file order dropped every new episode of a feed listed oldest first (serial shows,
/// archive feeds): its newest episodes come last. The window keeps at most `limit` entries, so a hostile feed is still
/// bounded, and once it is full an entry replaces the oldest dated entry kept only when its own date is strictly newer.
/// So:
/// - a feed listed newest first keeps exactly its first `limit` entries, as before (no later entry is newer);
/// - an entry whose date doesn't read never displaces anything, and is never displaced, so an undated feed keeps its
///   first `limit` entries in file order, as before;
/// - a tie keeps the entry that came first in the file.
///
/// The kept entries stay in file order; callers that want a date order sort them, as they did before.
public struct NewestFeedEntries<Element> {
    public let limit: Int
    private var kept: [Kept] = []
    private typealias Kept = (element: Element, date: Date?, overEarlier: Bool)
    /// Index in `kept` of the oldest dated entry, nil when none is dated. Recomputed only after a replacement.
    private var oldestDatedIndex: Int?

    public init(limit: Int) { self.limit = max(0, limit) }

    public var elements: [Element] { kept.map(\.element) }
    /// The kept entries that displaced an earlier one, in file order: the ones the first-`limit` rule would not have
    /// kept. Empty for a feed listed newest first.
    public var keptOverEarlier: [Element] { kept.filter(\.overEarlier).map(\.element) }
    /// The kept entries in file order, each with whether it displaced an earlier one.
    public var entries: [(element: Element, keptOverEarlier: Bool)] { kept.map { ($0.element, $0.overEarlier) } }

    public mutating func offer(_ element: Element, date: Date?) {
        guard limit > 0 else { return }
        if kept.count < limit {
            kept.append((element, date, false))
            if let date, Self.isAtOrBefore(date, oldestDatedIndex.flatMap { kept[$0].date }) {
                oldestDatedIndex = kept.count - 1
            }
            return
        }
        guard let date, let oldest = oldestDatedIndex, let oldestDate = kept[oldest].date, date > oldestDate else { return }
        kept.remove(at: oldest)
        kept.append((element, date, true))
        oldestDatedIndex = Self.oldestDated(in: kept)
    }

    /// The last of the equally old entries, so a later tie is the one that goes and file order breaks no tie twice.
    private static func oldestDated(in kept: [Kept]) -> Int? {
        var best: Int?
        for (index, entry) in kept.enumerated() {
            guard let date = entry.date, isAtOrBefore(date, best.flatMap { kept[$0].date }) else { continue }
            best = index
        }
        return best
    }

    /// True when `date` is as old as `current` or older, or nothing is dated yet.
    private static func isAtOrBefore(_ date: Date, _ current: Date?) -> Bool {
        guard let current else { return true }
        return date <= current
    }
}
