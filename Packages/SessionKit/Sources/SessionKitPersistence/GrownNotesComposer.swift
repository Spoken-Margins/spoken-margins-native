import Foundation
import SessionKit

/// Gathers the items and Margins a grown-notes folder (#6004) writes, from SQLite.
///
/// Every Margin with something to hold (every spoken one, written ones with words) is gathered, in listening order:
/// placed source Margins by place, then unplaced ones in the order recorded, then Margins on an AI reply.
public enum GrownNotesComposer {
    /// `sessionIds` nil reads every session; a set reads only those. `marginsSince` keeps only Margins recorded from then
    /// on, except the Margins in `earlierMargins` (`GrownNotesDestination.owedMargins`: what an older per-source folder
    /// switched over still owed, #5551), which are kept. `onlyItemID` gathers just that item (the first note, written before delivery is switched on).
    /// `tagLines` and `filedElsewhere` are by `sessionScopedId`: a Margin's vault tags (#6062), and the project notes of
    /// the same vault that hold a filed Margin's words instead.
    /// `onlyMargins` keeps only those Margins, by `sessionScopedId`: a project's filed ones (#6061). An item note that held
    /// one the listener has since moved is rewritten without it while the note is open. An item left with none of them is
    /// not returned at all, so its note is left as it was (Design rule 8), and a pass that runs before the filings are
    /// read can't take a note away.
    public static func items(
        store: SQLiteSessionStore, sessionIds: Set<String>? = nil, marginsSince: Date? = nil, onlyItemID: String? = nil,
        earlierMargins: Set<String> = [], onlyMargins: Set<String>? = nil, tagLines: [String: String] = [:],
        filedElsewhere: [String: [GrownFiledLink]] = [:]
    ) throws -> [GrownItem] {
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "grown-notes", displayName: "Grown notes", capabilities: [:]),
            repository: store
        )
        let sessions: [Session]
        if let onlyItemID {
            sessions = try store.loadSessions(itemId: onlyItemID)
        } else if let sessionIds {
            sessions = try sessionIds.sorted().compactMap { try store.loadSession(id: $0) }
        } else {
            sessions = try store.loadSessions()
        }
        var itemOrder: [String] = []
        var seen: Set<String> = []
        for session in sessions where seen.insert(session.itemId).inserted { itemOrder.append(session.itemId) }
        var items: [GrownItem] = []
        for itemId in itemOrder {
            try Task.checkCancellation()
            guard let item = try? store.loadItem(id: itemId), item.deletedAt == nil, !item.isKeptOutOfNotes else { continue } // #5603
            // All the item's sessions, not only the ones in scope: the item's note holds every Margin.
            let itemSessions = try store.loadSessions(itemId: itemId).sorted {
                ($0.createdAt ?? .distantPast, $0.id) < ($1.createdAt ?? .distantPast, $1.id)
            }
            var placed: [(margin: GrownMargin, ms: Int?, percent: Int, offset: Int?, index: Int)] = []
            var unplaced: [GrownMargin] = []
            var onReplies: [GrownMargin] = []
            var index = 0
            for session in itemSessions {
                let stored = try store.loadInterjections(sessionId: session.id).filter { $0.status == "active" }
                guard !stored.isEmpty else { continue }
                let export = try engine.buildExport(options: MarginNoteComposer.itemNoteOptions(sessionId: session.id))
                let exported = Dictionary(export.interjections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for margin in stored.sorted(by: { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }) {
                    let words = margin.cleanedTranscript ?? margin.transcript
                    guard SessionExportMarkdownRenderer.writesMarginNote(captureKind: margin.captureKind, text: words) else { continue }
                    if let marginsSince, margin.recordedAt(in: session) < marginsSince, !earlierMargins.contains(margin.sessionScopedId),
                       !earlierMargins.contains(margin.id) { continue } // a bare id: saved before #7232
                    if let onlyMargins, !onlyMargins.contains(margin.sessionScopedId) { continue }
                    let exportedMargin = exported[margin.id]
                    var grown = GrownMargin(
                        id: margin.id, sessionId: session.id, words: words, hasPlace: margin.hasPlace,
                        mediaTimeMs: exportedMargin?.mediaTimeMs, roughPercent: margin.roughPercent,
                        onSource: margin.targetType == .item,
                        contextBefore: exportedMargin?.anchorBefore ?? "",
                        tagsLine: tagLines[margin.sessionScopedId], // Words leave this note only for a note that has them.
                        filedIn: (filedElsewhere[margin.sessionScopedId] ?? []).filter { (words ?? "").isEmpty || $0.holdsWords },
                        stanceLine: margin.mark?.stance.map { "Stance: \($0.title)" }
                    )
                    grown.recordedAt = margin.createdAt
                    index += 1
                    if !grown.onSource { onReplies.append(grown) }
                    else if !grown.hasPlace { unplaced.append(grown) }
                    else { placed.append((grown, exportedMargin?.mediaTimeMs, margin.roughPercent, exportedMargin?.sourceCharOffset, index)) }
                }
            }
            let ordered = placed.sorted { a, b in
                if let am = a.ms, let bm = b.ms, am != bm { return am < bm }
                if a.ms == nil || b.ms == nil, a.percent != b.percent { return a.percent < b.percent }
                if let ao = a.offset, let bo = b.offset, ao != bo { return ao < bo }
                return a.index < b.index
            }.map(\.margin) + unplaced + onReplies
            guard !ordered.isEmpty else { continue }
            items.append(GrownItem(
                id: item.id, title: item.title, source: AutomaticSourceAccess.sendableLink(item.externalReference, of: item),
                publisher: VaultNoteNames.publisher(showTitle: item.showTitle, sourceTitle: item.sourceTitle, externalReference: item.externalReference),
                margins: ordered
            ))
        }
        return items
    }
}
