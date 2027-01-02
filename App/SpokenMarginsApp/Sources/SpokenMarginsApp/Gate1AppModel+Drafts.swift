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
        // "Still only the free opening" says more than "already in your Library" (#7148).
        if outcome == .alreadyHere, libraryItems.first(where: { $0.id == itemId })?.openingOnly == true,
           reportFreeOpening(title: title, itemId: itemId, alreadyHere: true) {
            return
        }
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
                perform: { [weak self] in self?.keepDraftSeparate(itemId: itemId) },
                isDone: { [weak self] in
                    guard let self else { return true }
                    return FeedbackBannerSurroundings.isDone(.keepSeparate, itemId: itemId, context: feedbackSurroundings)
                })
        case .open:
            action = UserFeedbackEvent.Action(
                title: "Open", accessibilityLabel: "Open \(title)", identifier: "app.feedback.openItem",
                perform: { [weak self] in self?.openItem(id: itemId) },
                isDone: { [weak self] in
                    guard let self else { return true }
                    return FeedbackBannerSurroundings.isDone(.open, itemId: itemId, context: feedbackSurroundings)
                })
        case nil:
            action = nil
        }
        reportSuccess(message)
        presentFeedback(UserFeedbackEvent(
            kind: .success, message: message, action: action, symbol: AddedToLibraryConfirmation.symbol(for: outcome),
            wholeSentence: AddedToLibraryConfirmation.bannerMessage(for: outcome, title: title)))
    }

    /// A pasted text is matched after it is saved (#6006), off the main thread. Only a link or a question is written: a
    /// paste whose words are already here stays the item it is. A match shows the import banner in place of "Added".
    func checkPastedDraft(_ item: Item) {
        guard let store else { return }
        Task {
            let found = try? await Self.offMain { () -> DraftImportResult? in
                guard case .add(_, let draft) = try DraftImportPlanner.plan(
                    item, fileNameStem: nil, repository: store, excluding: item.id), let link = draft.link
                else { return nil }
                try store.saveDraftLink(link)
                return draft
            }
            guard let draft = found ?? nil else { return }
            hangTelemetry.labels.scoped("checkPastedDraft") {
                refreshLibraryRowsInBackground(mustPublish: true)
                if selectedItem.id == item.id { refreshSelectedItemInBackground() }
                reportImportOutcome(draft.outcome, title: item.title, itemId: item.id)
            }
        }
    }

    /// Takes a draft out of its document: it becomes its own document, and a later draft follows the one before it.
    /// Nothing is deleted and nothing asks first; "Make it a draft of…" puts it back.
    func keepDraftSeparate(itemId: String) {
        changeDraftLinks(context: "Keep separate failed") { links, _ in DraftLinkEdit.separate(itemId, links: links) }
    }

    /// The question panel's answers on an asked item: Add as draft links it to the document it shares a title with;
    /// Keep separate says it is its own.
    func answerDraftQuestion(itemId: String, addAsDraft: Bool) {
        guard let other = selectedItem.id == itemId ? selectedItem.drafts.question?.otherId : nil else { return }
        if addAsDraft {
            linkDraft(itemId: itemId, to: other)
        } else {
            changeDraftLinks(context: "Keep separate failed") { _, _ in
                [DraftLink(itemId: itemId, previousItemId: other, state: .separate, decidedBy: .listener)]
            }
        }
    }

    /// "Make it a draft of…": the listener links a document the rules missed (a renamed file, a heavy rewrite) to the
    /// newest draft of another.
    func linkDraft(itemId: String, to previousItemId: String) {
        guard itemId != previousItemId else { return }
        // Always after the newest draft, so a document that gained a draft since the question was asked never branches.
        changeDraftLinks(context: "Make it a draft failed", needsSummaries: true) { links, summaries in
            let newest = DraftChains(links: links, items: summaries).newestLiveDraft(of: previousItemId)
            return [DraftLinkEdit.link(itemId, to: newest == itemId ? previousItemId : newest, links: links)]
        }
    }

    /// The Library rows `DraftMatch.takesPart` would take: file text and PDFs, and pasted text (#6006).
    nonisolated static func takesPartInDrafts(_ row: LibraryItemRow) -> Bool {
        DraftMatch.takesPart(referenceType: row.sourceReferenceType, mediaType: row.mediaType, reference: row.sourceReference)
    }

    /// The documents "Make it a draft of…" offers: text imported from a file, newest drafts only, not this one's own.
    /// The links and the Library's summaries are read off the main thread; the rows come from the Library already shown.
    func draftLinkTargets(for itemId: String) async -> [LibraryItemRow] {
        guard let store else { return [] }
        let candidates = libraryItems.filter { row in
            row.id != itemId && Self.takesPartInDrafts(row) && !row.isOlderDraft
        }
        let candidateIds = candidates.map(\.id)
        let otherDocuments = (try? await Self.offMain { () -> Set<String> in
            let links = (try? store.loadDraftLinks()) ?? []
            let summaries = (try? store.listItemSummaries(includeDeleted: false)) ?? []
            let chains = DraftChains(links: links, items: summaries)
            let ownRoot = chains.root(of: itemId)
            return Set(candidateIds.filter { chains.root(of: $0) != ownRoot })
        }) ?? []
        return candidates.filter { otherDocuments.contains($0.id) }
    }

    /// The Library row's delete: a document with several drafts moves all of them to Recently Deleted, and Undo brings
    /// them all back. Any other row moves only itself, as before. The item screen's own delete always moves one draft.
    /// Which drafts belong together is read off the main thread.
    func moveDocumentToTrash(row: LibraryItemRow) {
        guard row.draftNumber != nil, let store else {
            moveItemToTrash(id: row.id)
            return
        }
        let rowId = row.id
        Task {
            let ids = (try? await Self.offMain { () -> [String] in
                let links = try store.loadDraftLinks()
                let summaries = try store.listItemSummaries(includeDeleted: true)
                let live = Set(summaries.filter { $0.deletedAt == nil }.map(\.id))
                return DraftChains(links: links, items: summaries).allDraftIds(of: rowId).filter(live.contains)
            }) ?? []
            hangTelemetry.labels.scoped("moveDocumentToTrash") {
                if ids.count > 1 { moveItemsToTrash(ids) } else { moveItemToTrash(id: rowId) }
            }
        }
    }

    /// Reads the draft links (and, when the edit needs them, the Library's summaries) and saves the edit's links, all
    /// off the main thread, then refreshes the screens.
    private func changeDraftLinks(
        context: String, needsSummaries: Bool = false,
        _ edit: @escaping @Sendable ([DraftLink], [LibraryItemSummary]) -> [DraftLink]
    ) {
        let store: SQLiteSessionStore
        do { store = try requireStore() } catch { reportFailure(error, context: context); return }
        Task {
            do {
                try await Self.offMain {
                    let links = try store.loadDraftLinks()
                    let summaries = needsSummaries ? try store.listItemSummaries(includeDeleted: true) : []
                    for link in edit(links, summaries) { try store.saveDraftLink(link) }
                }
                hangTelemetry.labels.scoped("changeDraftLinks") {
                    refreshLibraryRowsInBackground(mustPublish: true)
                    refreshSelectedItemInBackground()
                }
            } catch {
                reportFailure(error, context: context)
            }
        }
    }

    /// An item's drafts and Margin placements, for a screen showing an item other than the open one: the reading view
    /// opened on an earlier draft or from the Margins tab (#5523). Read off the main thread.
    func loadDraftDetail(itemId: String) async -> DraftDetail {
        if itemId == selectedItem.id { return selectedItem.drafts }
        guard let store = try? requireStore() else { return DraftDetail() }
        return (try? await Self.offMain { () -> DraftDetail in
            let item = try store.loadItem(id: itemId)
            let own = try store.loadInterjections(itemId: itemId).filter { $0.status == "active" }
            return DraftDetailLoader.load(item: item, ownMargins: own, store: store)
        }) ?? DraftDetail()
    }

    /// Where one of the listener's Margins is in its item's text now (#5523), for Margin details opened on any item: the
    /// open item's from its detail, another's read off the main thread with the check the engine makes as it plays.
    func marginPlacement(of margin: Interjection) async -> MarginPlacement {
        if margin.itemId == selectedItem.id { return selectedItem.drafts.placement(of: margin.id) }
        guard margin.targetType == .item, let store = try? requireStore() else { return .placed }
        return (try? await Self.offMain { () -> MarginPlacement in
            let item = try store.loadItem(id: margin.itemId)
            guard let text = item.text else { return .placed }
            return MarginPlacementCheck.placement(of: margin, text: text, externalReference: item.externalReference)
        }) ?? .placed
    }

    /// The playing item's draft number when its document has more than one draft (#5523), for the mini-player.
    var playbackDraftNumber: Int? {
        guard let itemId = snapshot.itemId else { return nil }
        if itemId == selectedItem.id { return selectedItem.drafts.showsDraftLine ? selectedItem.drafts.number : nil }
        return libraryItems.first { $0.id == itemId }?.draftNumber
    }

    /// An item's draft number when its document has more than one draft (#5523), for the Margins tab's group heading.
    func draftNumber(itemId: String) -> Int? {
        libraryItems.first { $0.id == itemId }?.draftNumber
    }
}
