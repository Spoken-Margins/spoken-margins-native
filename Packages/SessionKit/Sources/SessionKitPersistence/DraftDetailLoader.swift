import Foundation
import SessionKit

/// Reads an item's `DraftDetail` (#5523). Most items have no draft link and were never written over: for those it reads
/// only the links, and the placement check returns at once.
public enum DraftDetailLoader {
    public static func load(item: Item, ownMargins: [Interjection], store: SQLiteSessionStore) -> DraftDetail {
        var detail = DraftDetail()
        detail.placements = MarginPlacementCheck.placements(
            margins: ownMargins, text: item.text ?? "", externalReference: item.externalReference)
        if !detail.placements.isEmpty { detail.textCharacterCount = item.text?.count }
        let links = (try? store.loadDraftLinks()) ?? []
        guard links.contains(where: { $0.itemId == item.id || $0.previousItemId == item.id || ($0.earlierItemIds ?? []).contains(item.id) })
        else { return detail }
        // Only the items the links name are read, as summaries: never the whole Library.
        var ids = Set(links.flatMap { [$0.itemId, $0.previousItemId] + ($0.earlierItemIds ?? []) })
        ids.insert(item.id)
        let summaries = ids.compactMap { try? store.loadItemSummary(id: $0) }
        let chains = DraftChains(links: links, items: summaries)
        let byId = Dictionary(summaries.map { ($0.id, $0) }, uniquingKeysWith: { lhs, _ in lhs })
        func ownCount(_ id: String) -> Int {
            id == item.id ? ownMargins.count : ((try? store.loadInterjections(itemId: id)) ?? []).filter { $0.status == "active" }.count
        }

        let drafts = chains.drafts(of: item.id)
        if drafts.count > 1 {
            detail.total = drafts.count
            detail.number = drafts.first { $0.id == item.id }?.number
            detail.rows = drafts.filter { !$0.isDeleted }.reversed().map { draft in
                DraftDetail.Row(
                    id: draft.id, number: draft.number, addedAt: draft.addedAt,
                    textCharacterCount: byId[draft.id]?.textCharacterCount, ownMarginCount: ownCount(draft.id))
            }
            let myNumber = detail.number ?? 0
            let myText = item.text ?? ""
            // One row per earlier draft in the Library that has Margins, newest first.
            for draft in drafts.reversed() where draft.number < myNumber && !draft.isDeleted {
                let margins = ((try? store.loadInterjections(itemId: draft.id)) ?? []).filter { $0.status == "active" }
                guard !margins.isEmpty else { continue }
                let earlierText = (try? store.loadItem(id: draft.id).text) ?? nil
                let revised = earlierText.map { DraftRevision.revisedMarginIds(margins: margins, earlierText: $0, laterText: myText) } ?? []
                detail.earlierMargins.append(.init(id: draft.id, number: draft.number, marginCount: margins.count, revisedCount: revised.count))
            }
            // What changed since the draft before this one (#6006): in Recently Deleted or not; deleted for good, the newest
            // earlier draft left (`DraftChains.previous` follows `earlierItemIds`).
            if let previous = chains.previous(of: item.id), let number = drafts.first(where: { $0.id == previous })?.number,
               let earlierText = (try? store.loadItem(id: previous).text) ?? nil, let laterText = item.text {
                let margins = ((try? store.loadInterjections(itemId: previous)) ?? []).filter { $0.status == "active" }
                detail.changes = DraftChanges.plan(
                    earlierId: previous, earlierNumber: number, earlierText: earlierText, earlierMargins: margins,
                    laterText: laterText)
            }
            // This draft's own Margins whose passage the newest draft in the Library changed.
            if let newest = drafts.last(where: { !$0.isDeleted }), newest.number > myNumber,
               let newestText = (try? store.loadItem(id: newest.id).text) ?? nil {
                for id in DraftRevision.revisedMarginIds(margins: ownMargins, earlierText: myText, laterText: newestText) {
                    detail.revisedInByMarginId[id] = newest.number
                }
            }
        }
        if let other = chains.askedAbout(item.id), let summary = byId[other] {
            let reason = links.last { $0.itemId == item.id && $0.state == .asked }?.reason ?? .sameTitle
            var share: Double?
            if reason == .similarWords, let mine = item.text, let theirs = (try? store.loadItem(id: other).text) ?? nil {
                share = DraftMatch.similarity(of: theirs, to: mine)
            }
            detail.question = DraftDetail.Question(
                otherId: other, otherTitle: summary.title, otherAddedAt: summary.createdAt,
                otherTextCharacterCount: summary.textCharacterCount, otherMarginCount: ownCount(other),
                wouldBeNumber: chains.drafts(of: other).count + 1, reason: reason, sameWordsShare: share)
        }
        return detail
    }
}
