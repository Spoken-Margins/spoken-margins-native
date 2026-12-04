import Foundation
import SessionKit
import SessionKitPersistence

/// Revised drafts of a document imported from a file (#5523): the banner an import ends with, Keep separate, the question
/// panel's answers, "Make it a draft of…", and deleting a whole document. The rules are SessionKit's (`DraftMatch`,
/// `DraftChains`, `DraftLinkEdit`); this only runs them against the store and refreshes the screens.
extension Gate1AppModel {
    /// The banner for an imported file that was a new draft, the same text again, or asked about. `.added` keeps the
    /// usual "Added … to Library." with Play now.
    func reportImportOutcome(_ outcome: ImportOutcome, title: String, itemId: String) {
        guard let message = AddedToLibraryConfirmation.message(for: outcome, title: title) else {
            reportAddedToLibrary(title: title, itemId: itemId)
            return
        }
        if outcome != .alreadyHere { startPublicSourceCheck(itemId: itemId) } // a new item the listener added (#3449)
        let action: UserFeedbackEvent.Action?
        switch AddedToLibraryConfirmation.action(for: outcome) {
        case .keepSeparate:
            action = UserFeedbackEvent.Action(
                title: "Keep separate",
                accessibilityLabel: "Keep separate, make \(title) its own document",
                identifier: "app.feedback.keepSeparate",
                perform: { [weak self] in self?.keepDraftSeparate(itemId: itemId) })
        case .open:
            action = UserFeedbackEvent.Action(
                title: "Open", accessibilityLabel: "Open \(title)", identifier: "app.feedback.openItem",
                perform: { [weak self] in self?.openItem(id: itemId) })
        case nil:
            action = nil
        }
        reportSuccess(message)
        presentFeedback(UserFeedbackEvent(
            kind: .success, message: message, action: action, symbol: AddedToLibraryConfirmation.symbol(for: outcome)))
    }

    /// Takes a draft out of its document: it becomes its own document, and a later draft follows the one before it.
    /// Nothing is deleted and nothing asks first; "Make it a draft of…" puts it back.
    func keepDraftSeparate(itemId: String) {
        changeDraftLinks(context: "Keep separate failed") { links in DraftLinkEdit.separate(itemId, links: links) }
    }

    /// The question panel's answers on an asked item: Add as draft links it to the document it shares a title with;
    /// Keep separate says it is its own.
    func answerDraftQuestion(itemId: String, addAsDraft: Bool) {
        guard let other = selectedItem.id == itemId ? selectedItem.drafts.question?.otherId : nil else { return }
        if addAsDraft {
            linkDraft(itemId: itemId, to: other)
        } else {
            changeDraftLinks(context: "Keep separate failed") { _ in
                [DraftLink(itemId: itemId, previousItemId: other, state: .separate, decidedBy: .listener)]
            }
        }
    }

    /// "Make it a draft of…": the listener links a document the rules missed (a renamed file, a heavy rewrite) to the
    /// newest draft of another.
    func linkDraft(itemId: String, to previousItemId: String) {
        guard itemId != previousItemId else { return }
        // Always after the newest draft, so a document that gained a draft since the question was asked never branches.
        let summaries = (try? store?.listItemSummaries(includeDeleted: true)) ?? []
        changeDraftLinks(context: "Make it a draft failed") { links in
            let newest = DraftChains(links: links, items: summaries).newestLiveDraft(of: previousItemId)
            return [DraftLinkEdit.link(itemId, to: newest == itemId ? previousItemId : newest, links: links)]
        }
    }

    /// The documents "Make it a draft of…" offers: text imported from a file, newest drafts only, not this one's own.
    func draftLinkTargets(for itemId: String) -> [LibraryItemRow] {
        guard let store else { return [] }
        let links = (try? store.loadDraftLinks()) ?? []
        let summaries = (try? store.listItemSummaries(includeDeleted: false)) ?? []
        let chains = DraftChains(links: links, items: summaries)
        let ownRoot = chains.root(of: itemId)
        return libraryItems.filter { row in
            row.id != itemId && row.sourceReferenceType == "file" && row.mediaType == "text" && !row.isOlderDraft
                && chains.root(of: row.id) != ownRoot
        }
    }

    /// The Library row's delete: a document with several drafts moves all of them to Recently Deleted, and Undo brings
    /// them all back. Any other row moves only itself, as before. The item screen's own delete always moves one draft.
    func moveDocumentToTrash(row: LibraryItemRow) {
        guard row.draftNumber != nil, let store,
              let links = try? store.loadDraftLinks(),
              let summaries = try? store.listItemSummaries(includeDeleted: true) else {
            moveItemToTrash(id: row.id)
            return
        }
        let live = Set(summaries.filter { $0.deletedAt == nil }.map(\.id))
        let ids = DraftChains(links: links, items: summaries).allDraftIds(of: row.id).filter(live.contains)
        guard ids.count > 1 else {
            moveItemToTrash(id: row.id)
            return
        }
        moveItemsToTrash(ids)
    }

    private func changeDraftLinks(context: String, _ edit: ([DraftLink]) -> [DraftLink]) {
        do {
            let store = try requireStore()
            for link in edit(try store.loadDraftLinks()) { try store.saveDraftLink(link) }
            refreshLibraryRowsInBackground(mustPublish: true)
            refreshSelectedItemInBackground()
        } catch {
            reportFailure(error, context: context)
        }
    }
}
