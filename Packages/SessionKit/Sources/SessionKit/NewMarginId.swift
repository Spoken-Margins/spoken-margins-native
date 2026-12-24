import Foundation

/// A new recorded Margin's id, and the one place a new Margin is stored (#6182).
///
/// The id was "the session's Margins as loaded, plus one". A row set aside in quarantine, or a moved Margin's row
/// removed by Undo, drops that count, so the next Margin took an id a live Margin still held and the save, an upsert,
/// replaced that Margin's record. Its recording stayed on disk with nothing pointing at it.
///
/// Now the number is past every number the session has used, live or set aside, and never one it holds. The format
/// (`ij-007`, `ij-ai-007`) and every existing id stay as they are.
public enum NewMarginId {
    /// The id for a new Margin of `targetType`. `liveIds` are the ids of the session's stored Margins, `setAsideIds`
    /// those of its rows in quarantine. With no gaps this is the old "count plus one".
    public static func pick(targetType: InterjectionTargetType, liveIds: [String], setAsideIds: [String]) -> String {
        let taken = Set(liveIds).union(setAsideIds)
        let idPrefix = prefix(for: targetType)
        let highest = taken.compactMap { number(in: $0, prefix: idPrefix) }.max() ?? 0
        var next = max(liveIds.count + 1, highest + 1)
        while taken.contains(Interjection.makeId(number: next, targetType: targetType)) { next += 1 }
        return Interjection.makeId(number: next, targetType: targetType)
    }

    /// Stores `margin` as a new Margin of its session under a fresh id, and returns it as stored. A store that can
    /// (`NewMarginStoring`, the SQLite store) picks the id and inserts in one transaction, and refuses rather than
    /// replace a row; any other repository is read and then written.
    public static func store(_ margin: Interjection, in repository: ListeningSessionRepository) throws -> Interjection {
        if let store = repository as? NewMarginStoring { return try store.saveNewInterjection(margin) }
        var stored = margin
        stored.id = pick(
            targetType: margin.targetType,
            liveIds: try repository.loadInterjections(sessionId: margin.sessionId).map(\.id),
            setAsideIds: [])
        try repository.saveInterjection(stored)
        return stored
    }

    static func prefix(for targetType: InterjectionTargetType) -> String {
        targetType == .assistantTurn ? "ij-ai-" : "ij-"
    }

    /// 7 for "ij-007" under "ij-"; nil for "ij-ai-007", "ij-written-…" or anything else.
    static func number(in id: String, prefix: String) -> Int? {
        guard id.hasPrefix(prefix) else { return nil }
        let digits = id.dropFirst(prefix.count)
        guard !digits.isEmpty, digits.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        return Int(digits)
    }
}

/// A repository that stores a new Margin under an id it picks itself, in one transaction, never replacing a row (#6182).
public protocol NewMarginStoring: AnyObject {
    /// Picks `margin`'s id with `NewMarginId.pick` from the session's live and quarantined rows, inserts it, and returns
    /// it with that id. Throws, writing nothing, if the row exists after all.
    func saveNewInterjection(_ margin: Interjection) throws -> Interjection
}
