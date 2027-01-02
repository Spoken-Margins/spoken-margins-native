import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
#if canImport(UIKit)
import UIKit
#endif

/// "Find the good parts" (#5475): the sheet's taps and the other routes a stop reply arrives by. Thin: what a reply means,
/// where each stop lands and what Add stores are `StopLayerPlan` (SessionKitSharing), read and written off the main actor;
/// what the sheet shows is `GoodPartsModel`. Nothing here seeks, plays or pauses.
extension Gate1AppModel {
    // MARK: Opening the sheet

    /// The ⋯ row on Now's Listening options or the item screen: the sheet for the open item. Manage when the item already
    /// has a live set, Paste within a day of an ask, Ask otherwise. A stop set's card passes its `layerId`, so Manage (and
    /// its Remove) is that set even when the item has another.
    func openFindGoodParts(layerId: String? = nil) {
        let item = selectedItem
        guard !item.id.isEmpty else { return }
        let sheet = makeGoodPartsSheet(item: item, phase: .ask)
        if let live = liveStopSet(in: item, layerId: layerId) {
            let managed = StopLayerPlan.managed(layer: live.layer, records: live.records, item: goodPartsItemText(item))
            let managing = GoodPartsModel.Sheet(sheet, phase: .manage(managed))
            goodParts.answers = nil
            // A set that asks shows once its answers are read, so no row grows under Ask again and Remove (#6345, #6478).
            if managed.hasDecisions {
                showManageSheet(managing, withAnswersTo: live.layer)
            } else {
                goodParts.sheet = managing
            }
        } else if let ask = GoodPartsAsk.recent(itemId: item.id) {
            goodParts.sheet = GoodPartsModel.Sheet(sheet, phase: .paste(askedAt: ask.askedAt))
        } else {
            goodParts.sheet = sheet
        }
    }

    private func makeGoodPartsSheet(item: ItemDetailState, phase: GoodPartsModel.Phase) -> GoodPartsModel.Sheet {
        let source = GoodPartsSheetWords.source(originalSourceURL: item.sendableSourceURL, externalReference: item.externalReference)
        let length = item.lengthTextCharacterCount ?? item.text.utf16.count
        return GoodPartsModel.Sheet(
            itemId: item.id, title: item.title,
            kindLine: GoodPartsSheetWords.kindLine(source: source, textCharacterCount: length),
            sourceLine: GoodPartsSheetWords.sourceLine(source: source),
            source: source,
            strip: GoodPartsStripModel.make(chapters: item.chapters, textLength: item.text.utf16.count),
            phase: phase)
    }

    /// The item's live stop set `layerId`, else its newest, from the detail already loaded (no store read on the main actor).
    private func liveStopSet(in item: ItemDetailState, layerId: String?) -> (layer: ImportedCommentaryLayer, records: [ImportedCommentaryInterjection])? {
        ImportedCommentaryLayer.stopSetToManage(in: item.importedCommentaryLayers, layerId: layerId)
            .map { ($0, item.importedCommentaryInterjections[$0.id] ?? []) }
    }

    private func goodPartsItemText(_ item: ItemDetailState) -> StopLayerPlan.ItemText? {
        item.text.isEmpty ? nil : StopLayerPlan.ItemText(id: item.id, title: item.title, text: item.text, chapters: item.chapters)
    }

    // MARK: Ask

    /// Ask your AI (and Ask again): the prompt goes to the share sheet and the pasteboard, with the app's text of the item as
    /// a file for something brought in. The ask is remembered for a day, so reopening the sheet opens on Paste.
    func goodPartsAsk() {
        guard let sheet = goodParts.sheet else { return }
        let prompt = GoodPartsPrompt.make(title: sheet.title, source: sheet.source)
        #if canImport(UIKit)
        UIPasteboard.general.string = prompt
        #endif
        let itemId = sheet.itemId
        // A brought-in item's text goes along as a file, written off the main thread. A sheet opened from a pasted reply
        // can be for an item that isn't the open one: its text is read from the store.
        let attachesText: Bool
        if case .attachedText = sheet.source { attachesText = true } else { attachesText = false }
        let openText: String? = attachesText && selectedItem.id == itemId && !selectedItem.text.isEmpty ? selectedItem.text : nil
        let store = store
        let fileName = GoodPartsSheetWords.textFileName(title: sheet.title)
        Task { [weak self] in
            let file: URL? = await Task.detached(priority: .userInitiated) { () -> URL? in
                var text = openText
                if text == nil, attachesText, let store {
                    text = try? await StoreReader(store).read(priority: .userInitiated) { store in
                        StopLayerPlan.itemText(id: itemId, store: store)?.text
                    }
                }
                guard let text, !text.isEmpty else { return nil }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
                return (try? Data(text.utf8).write(to: url, options: .atomic)) == nil ? nil : url
            }.value
            guard self != nil else { return }
            ShareFilePresenter.present(items: [prompt] + (file.map { [$0] } ?? [])) { [weak self] in
                let now = Date()
                GoodPartsAsk.record(itemId: itemId, at: now)
                self?.goodParts.setPhase(.paste(askedAt: now), itemId: itemId)
            }
        }
    }

    // MARK: Paste

    /// Paste your AI's reply: read the pasteboard on the tap (#5608), then, off the main actor, find the item's entry and
    /// place its stops. The sheet keeps its strip while that runs.
    func goodPartsPaste() {
        guard let sheet = goodParts.sheet, let store else { return }
        let askedAt = sheet.phase.askedAt
        #if canImport(UIKit)
        let pasted = UIPasteboard.general.string
        #else
        let pasted: String? = nil
        #endif
        let item = selectedItem.id == sheet.itemId ? selectedItem : nil
        let itemId = sheet.itemId
        let title = sheet.title
        let urls = [item?.externalReference, item?.originalSourceURL?.absoluteString].compactMap { $0 }.filter { !$0.isEmpty }
        goodParts.setPhase(.reading(askedAt: askedAt), itemId: itemId)
        Task { [weak self] in
            let phase: GoodPartsModel.Phase? = try? await StoreReader(store).read(priority: .userInitiated) { store in
                let candidate = StopLayerPlan.Candidate(id: itemId, title: title, urls: urls)
                let library = StopLayerPlan.candidates(from: try store.listItemSummaries())
                switch StopLayerPlan.readSheetPaste(pasted, item: candidate, library: library) {
                case .refused(let message):
                    return .refused(message, askedAt: askedAt)
                case .stops(let reply, let entry):
                    guard let text = StopLayerPlan.itemText(id: itemId, store: store) else {
                        return .refused(StopLayerPlan.pendingReason, askedAt: askedAt)
                    }
                    let existing = try StopLayerPlan.existingSets(itemId: itemId, store: store)
                    return .preview(StopLayerPlan.preview(reply: reply, entry: entry, item: text, existing: existing))
                }
            }
            guard let self else { return }
            self.goodParts.setPhase(phase ?? .refused(StopLayerPlan.noStopsMessage, askedAt: askedAt), itemId: itemId)
            if case .refused(let message, _) = phase { Self.announceGoodParts(message) }
        }
    }

    // MARK: Add, Not now, Remove

    /// Add N stops (or bring a removed set back). Two taps store one set: `isAdding` holds the second, and the digest makes
    /// the same set one layer whatever happens.
    func goodPartsAdd() {
        guard let sheet = goodParts.sheet, case .preview(let preview) = sheet.phase, !preview.nothingFound,
              !goodParts.isAdding, let store else { return }
        goodParts.isAdding = true
        let itemId = sheet.itemId
        Task { [weak self] in
            let result: StopLayerPlan.AddResult?
            do {
                result = try await StoreReader(store).read(priority: .userInitiated) { store -> StopLayerPlan.AddResult? in
                    guard let identity = StopLayerPlan.identity(id: itemId, store: store) else { return nil }
                    return try StopLayerPlan.add(preview, identity: identity, store: store, now: Date())
                }
            } catch {
                self?.goodParts.isAdding = false
                self?.reportFailure(error, context: "Couldn't add the stops.", itemId: itemId)
                return
            }
            guard let self else { return }
            self.goodParts.isAdding = false
            guard result != nil else { return self.reportFailure("Couldn't add the stops.", itemId: itemId) }
            GoodPartsAsk.clear(itemId: itemId)
            // A pasted list's reply: Your AI's paste row and Last list now say what the list added (#6373).
            if sheet.fromListArrival {
                self.goodParts.storedArrivalSheetID = sheet.id
                LinkListArrivalRecord(title: nil, date: Date(), summary: preview.addedSummary(itemTitle: sheet.title)).save()
            }
            self.goodParts.close()
            Self.announceGoodParts(preview.addedAnnouncement)
            self.refreshAfterStopChange(itemId: itemId)
        }
    }

    /// Not now: closes and writes nothing. The ask is forgotten only for a reply that was read (the listener declined it).
    func goodPartsNotNow() {
        // A pasted list's Preview writes "Not added" to Your AI's Last list as it closes (`GoodPartsModel.sheet`, #6373).
        if let sheet = goodParts.sheet, case .preview = sheet.phase { GoodPartsAsk.clear(itemId: sheet.itemId) }
        goodParts.close()
    }

    /// Manage's Remove these stops: no confirmation, an Undo for a few seconds.
    func goodPartsRemove() {
        guard let sheet = goodParts.sheet, case .manage(let managed) = sheet.phase, let store else { return }
        let itemId = sheet.itemId
        let layerId = managed.layerId
        goodParts.close()
        Task { [weak self] in
            do {
                try await StoreReader(store).read(priority: .userInitiated) { store in
                    try StopLayerPlan.remove(layerId: layerId, store: store, now: Date())
                }
            } catch {
                self?.reportFailure(error, context: "Couldn't remove the stops.", itemId: itemId)
                return
            }
            guard let self else { return }
            self.refreshAfterStopChange(itemId: itemId)
            self.reportConfirmation(GoodPartsSheetWords.removedConfirmation, action: UserFeedbackEvent.Action(
                title: "Undo", accessibilityLabel: "Undo removing the stops", identifier: "goodParts.undoRemove",
                perform: { [weak self] in self?.undoGoodPartsRemove(layerId: layerId, itemId: itemId) }))
        }
    }

    private func undoGoodPartsRemove(layerId: String, itemId: String) {
        guard let store else { return }
        Task { [weak self] in
            try? await StoreReader(store).read(priority: .userInitiated) { store in
                try StopLayerPlan.restore(layerId: layerId, store: store)
            }
            self?.refreshAfterStopChange(itemId: itemId)
        }
    }

    /// Manage's Ask again row, and Nothing found's Ask again: a fresh ask from the Ask state.
    func goodPartsStartOver() {
        guard let sheet = goodParts.sheet else { return }
        goodParts.sheet = GoodPartsModel.Sheet(sheet, phase: .ask)
        goodPartsAsk()
    }

    private func refreshAfterStopChange(itemId: String) {
        hangTelemetry.labels.scoped("goodParts.refresh") {
            if activeItemId == itemId { refreshSelectedItemInBackground() }
            refreshMarginRowsInBackground(forItem: itemId)
        }
    }

    private static func announceGoodParts(_ text: String) {
        #if canImport(UIKit)
        UIAccessibility.post(notification: .announcement, argument: text)
        #endif
    }

    // MARK: Other routes

    /// A reply for one item that came back the long way (Paste & go, the Library card, a file, the Conversation paste): the
    /// sheet opens on Preview for its item. False when the reply names no item in the Library, so the caller carries on.
    @discardableResult
    func openGoodPartsPreview(reply: StopLayerReply, preferredItemId: String?) async -> Bool {
        await presentGoodPartsPreview(reply: reply, preferredItemId: preferredItemId, fromListArrival: false) != nil
    }

    /// Opens Preview as `openGoodPartsPreview` does and returns what it shows and the item's title, nil when the reply
    /// names no item in the Library. `fromListArrival` makes Add write Your AI's Last list (#6373).
    func presentGoodPartsPreview(
        reply: StopLayerReply, preferredItemId: String?, fromListArrival: Bool
    ) async -> (preview: StopLayerPlan.Preview, itemTitle: String)? {
        guard let store, let first = reply.entries.first(where: { !$0.stops.isEmpty }) else { return nil }
        let opened: (detail: StopLayerPlan.ItemText, preview: StopLayerPlan.Preview, page: String?)? = try? await StoreReader(store).read(priority: .userInitiated) { store in
            let library = StopLayerPlan.candidates(from: try store.listItemSummaries())
            // For the playing item (the Conversation paste), the sheet's own rule: its link's entry, or a single entry
            // with stops that names no other item. Otherwise the entry's link or title finds the item.
            var item: StopLayerPlan.Candidate?
            var entry = first
            if let preferred = library.first(where: { $0.id == preferredItemId }),
               case .stops(_, let own) = StopLayerPlan.sheetEntry(reply, item: preferred, library: library) {
                item = preferred
                entry = own
            } else {
                item = StopLayerPlan.matchItem(first, in: library)
            }
            guard let item, let text = StopLayerPlan.itemText(id: item.id, store: store) else { return nil }
            let existing = try StopLayerPlan.existingSets(itemId: item.id, store: store)
            let page = item.urls.first.flatMap { link in
                (try? store.loadItem(id: item.id)).flatMap { AutomaticSourceAccess.sendableLink(link, of: $0) }
            }
            return (text, StopLayerPlan.preview(reply: reply, entry: entry, item: text, existing: existing), page)
        }
        guard let opened else { return nil }
        let source = GoodPartsSheetWords.source(itemLinks: [opened.page].compactMap { $0 })
        // A sheet still up at the root (the Conversation paste's closing, the Add sheet around the Files route) would
        // swallow this one: it waits for the root to clear, and this returns now so the route can close its own.
        goodParts.present(GoodPartsModel.Sheet(
            itemId: opened.detail.id, title: opened.detail.title,
            kindLine: GoodPartsSheetWords.kindLine(source: source, textCharacterCount: opened.detail.text.utf16.count),
            sourceLine: GoodPartsSheetWords.sourceLine(source: source), source: source,
            strip: GoodPartsStripModel.make(chapters: opened.detail.chapters, textLength: opened.detail.text.utf16.count),
            phase: .preview(opened.preview), fromListArrival: fromListArrival),
            whenClear: { ShareFilePresenter.rootHasPresentation() })
        return (opened.preview, opened.detail.title)
    }

    /// After a link list's own arrival: each entry's stops go on the item its link names, placed now when its text is on
    /// the phone and waiting otherwise. Returns the words the arrival line gains, nil when nothing was attached.
    func attachArrivalStops(_ reply: StopLayerReply, onItem: String? = nil) async -> String? {
        guard let store, reply.stopCount > 0 else { return nil }
        let attached: [(title: String, count: Int)] = (try? await StoreReader(store).read(priority: .userInitiated) { store in
            let library = StopLayerPlan.candidates(from: try store.listItemSummaries(), reply: reply, onItem: onItem)
            return try StopLayerPlan.attachArrival(
                reply: reply, library: library,
                identity: { StopLayerPlan.identity(id: $0, store: store) },
                text: { StopLayerPlan.itemText(id: $0, store: store) },
                store: store, now: Date())
        }) ?? []
        guard !attached.isEmpty else { return nil }
        refreshMarginRowsInBackground()
        if !activeItemId.isEmpty { refreshSelectedItemInBackground() }
        return StopLayerPlan.arrivalSuffix(reply: reply, attached: attached)
    }

    /// Places every stop set still waiting for its text (or placed on an older edition), at launch and after a list's
    /// texts have come in. Off the main actor; nothing changes on screen unless a set did.
    func placePendingStopsInBackground() {
        guard let store else { return }
        Task { [weak self] in
            let changed: [String] = (try? await StoreReader(store).read { store in
                try StopLayerPlan.placeAllPending(
                    layers: try store.loadImportedCommentaryLayers(),
                    text: { StopLayerPlan.itemText(id: $0, store: store) }, store: store)
            }) ?? []
            guard let self, !changed.isEmpty else { return }
            self.hangTelemetry.labels.scoped("goodParts.placePending") {
                if changed.contains(self.activeItemId) { self.refreshSelectedItemInBackground() }
                self.refreshMarginRowsInBackground()
            }
        }
    }
}
