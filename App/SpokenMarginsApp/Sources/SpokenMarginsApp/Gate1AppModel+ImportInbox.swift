import Foundation
import SessionKit

/// Import inbox presentation and ordered handoff drain. Moved out of `Gate1AppModel.swift` unchanged (#956).
extension Gate1AppModel {
    /// The handoff stores the extensions write to; tests inject their own (moved out of `Gate1AppModel.swift` for #1546).
    func resolvedSourceLinkHandoffStore() throws -> SourceLinkHandoffStore {
        if let sourceLinkHandoffStore {
            return sourceLinkHandoffStore
        }
        return try SourceLinkHandoffStore.appGroup()
    }

    func resolvedBrowserTextHandoffStore() throws -> Gate5BrowserTextHandoffStore {
        if let browserTextHandoffStore {
            return browserTextHandoffStore
        }
        return try Gate5BrowserTextHandoffStore.appGroup()
    }

    /// True while the pending-handoff drain runs, including the extra round a Retry or a link opened mid-drain asks for (#2136).
    var isImportingPendingSourceLinkHandoffs: Bool { pendingHandoffDrainGate.isRunning }

    func refreshImportInbox() {
        var entries: [ImportInboxEntry] = []
        // Why shares failed, as kinds and counts only, so an export can say why without any link or title (#5609).
        var failures: [(kind: String, reason: String)] = []
        do {
            for failed in try resolvedSourceLinkHandoffStore().failedHandoffs() {
                failures.append((kind: "link", reason: failed.reason))
                // Titled by what was shared, and never a container path (#6461).
                let label = ImportInboxShareLabel(inputURL: failed.handoff.inputURL, sourceSurface: failed.handoff.sourceSurface)
                entries.append(ImportInboxEntry(
                    id: "source:\(failed.id)",
                    payloadID: failed.id,
                    kind: .sourceLink,
                    title: label.title,
                    source: label.source,
                    reason: ImportInboxReason.plain(failed.reason),
                    safariAddress: failed.handoff.safariAddress
                ))
            }
        } catch {
            diagnostics["sourceLinkImportInbox"] = "unavailable:\(SafeErrorText.describe(error))"
        }
        do {
            for failed in try resolvedBrowserTextHandoffStore().failedHandoffs() {
                failures.append((kind: "article", reason: failed.reason))
                // A page's own title, and a source line only for a web address: never Safari's `data:` error page (#6750).
                let label = ImportInboxShareLabel(pageURL: failed.handoff.source.url, pageTitle: failed.handoff.source.title)
                entries.append(ImportInboxEntry(
                    id: "text:\(failed.id)",
                    payloadID: failed.id,
                    kind: .browserText,
                    title: label.title,
                    source: label.source,
                    reason: ImportInboxReason.plain(failed.reason)
                ))
            }
        } catch {
            diagnostics["browserTextImportInbox"] = "unavailable:\(SafeErrorText.describe(error))"
        }
        importInbox = entries
        diagnostics["importInboxFailures"] = ImportInboxReason.diagnosticSummary(failures)
    }

    /// "See why" on a failure banner: the Settings tab, showing the Import Inbox page (#4781). It refuses while a
    /// Margin is being recorded or written, and then leaves no request behind for a later visit to Settings.
    func openImportInbox() {
        guard !rejectNavigationOrSessionMutationWhileRecording("open_import_inbox") else { return }
        requestedSettingsPage = .importInbox
        showSettingsTab()
    }

    /// The page "See why" asked Settings to show, once: reading it clears it.
    func takeSettingsPageRequest() -> SettingsPage? {
        // Every Settings visit asks; setting nil over nil would still publish to every screen's feed (#4028).
        guard let page = requestedSettingsPage else { return nil }
        requestedSettingsPage = nil
        return page
    }

    /// True when the retry was queued, so the Inbox page can hold that entry's Retry while its import runs.
    @discardableResult
    func retryImportInboxEntry(_ entry: ImportInboxEntry) -> Bool {
        do {
            switch entry.kind {
            case .sourceLink:
                try resolvedSourceLinkHandoffStore().retryFailed(payloadID: entry.payloadID)
            case .browserText:
                try resolvedBrowserTextHandoffStore().retryFailed(payloadID: entry.payloadID)
            }
            // The entry leaves the list now, so if it fails the same way again it comes back as a change and the
            // Inbox page turns its Retry back on (#4781).
            refreshImportInbox()
            importPendingSourceLinkHandoffs()
            let arrivalId = (entry.kind == .sourceLink ? "link:" : "text:") + entry.payloadID
            postImportBanner(about: [arrivalId]) { [weak self] in self?.reportConfirmation("Import retry queued.") }
            return true
        } catch {
            reportFailure(error, context: "Import retry failed")
            return false
        }
    }

    /// The page "Open in Safari" opens for a failed link, remembering that this row is waiting for Safari's share (#6533).
    func openingInSafari(_ entry: ImportInboxEntry) -> URL? {
        guard let address = entry.safariAddress, let url = URL(string: address) else { return nil }
        safariOpenedShares.opened(payloadID: entry.payloadID, address: address)
        return url
    }

    /// A page's text arrived: the failed link it answers leaves the Inbox (#6533).
    func removeFailedSharesAnswered(byPageAt address: String) async {
        let answered = safariOpenedShares.answered(byPageAt: address)
        guard !answered.isEmpty, let store = try? resolvedSourceLinkHandoffStore() else { return }
        try? await Self.offMain { for id in answered { try store.deleteFailed(payloadID: id) } }
        refreshImportInbox()
    }

    func deleteImportInboxEntry(_ entry: ImportInboxEntry) {
        do {
            switch entry.kind {
            case .sourceLink:
                try resolvedSourceLinkHandoffStore().deleteFailed(payloadID: entry.payloadID)
            case .browserText:
                try resolvedBrowserTextHandoffStore().deleteFailed(payloadID: entry.payloadID)
            }
            refreshImportInbox()
            reportSuccess("Removed failed import.")
        } catch {
            reportFailure(error, context: "Import removal failed")
        }
    }

    func importPendingSourceLinkHandoffs() {
        Task { @MainActor in
            await importPendingHandoffsAsync()
        }
    }

    /// A `spokenmargins://source-link?payloadId=` open: checks the payload is still there off the main thread (the
    /// share extension wrote it into the shared folder), then lets the drain import it (#2510).
    func queueSourceLinkPayload(url: URL, payloadID: String) {
        // An id no hand-off writer makes names no file: quiet, like one already consumed, so a page can't raise a
        // failure banner with a crafted link (#6536).
        guard HandoffPayloadID.validated(payloadID) != nil else {
            diagnostics["lastSourceLinkPayloadCleanup"] = "refused_id"
            return
        }
        Task { @MainActor in
            do {
                let handoffStore = try resolvedSourceLinkHandoffStore()
                _ = try await Self.offMain { try SourceLinkHandoffURL.handoff(from: url, store: handoffStore) }
                diagnostics["lastSourceLinkPayloadCleanup"] = "queued:\(payloadID)"
                hangTelemetry.labels.scoped("sourceLinkPayload.queue") { importPendingSourceLinkHandoffs() }
            } catch SourceLinkHandoffStoreError.missingPayload(let payloadID) {
                diagnostics["lastSourceLinkPayloadCleanup"] = "already_consumed:\(payloadID)"
            } catch {
                reportFailure(error, context: "Source link import failed")
            }
        }
    }

    /// A browser-text open with a payload id: reads and deletes the payload file off the main thread and imports
    /// the page on it (#2510).
    func importBrowserTextPayload(payloadID: String) {
        // Claimed now, before the first suspension, so a drain that starts at the same foreground skips it and
        // the share still opens its item (#1437).
        // An id no hand-off writer makes names no file: quiet, like one already consumed (#6536).
        guard HandoffPayloadID.validated(payloadID) != nil else {
            diagnostics["lastBrowserTextPayloadCleanup"] = "refused_id"
            return
        }
        guard browserTextPayloadsInFlight.insert(payloadID).inserted else { return }
        Task { @MainActor in
            defer { browserTextPayloadsInFlight.remove(payloadID) }
            do {
                let handoffStore = try resolvedBrowserTextHandoffStore()
                let handoff = try await Self.offMain { try handoffStore.handoff(payloadID: payloadID) }
                noteShareSetupSeen(payloadID: payloadID) // read: setup is done whatever the import does (#5837)
                // Before the launch's Library read decides whether the pick is owed, the claim is only provisional: a
                // toolbar share on a later launch must still open and play its page, so wait for the decision (#5626).
                await firstRunArrivalSink?.launchDecided(ceiling: .seconds(10))
                // With something in Now Playing the import still shows its item and never touches playback (#1437).
                let hadSession = hasActiveSession
                // While the first-run pick claims what arrives, the page joins its arrival: no item screen, no start (#5626).
                let imported: Bool
                switch await paperInstead(of: handoff) { // the Safari button on a paper's page (#7201)
                case .paper(let itemId, let outcome):
                    importClippedPaper(itemId: itemId, outcome: outcome, title: handoff.source.title, payloadID: payloadID)
                    imported = true
                case .page(let page):
                    imported = hangTelemetry.labels.scoped("browserTextPayload.import") {
                        firstRunArrivalSink?.isClaiming == true ? importClippedPageForArrival(page, payloadID: payloadID) : importClippedPage(page)
                    }
                }
                if imported {
                    await removeFailedSharesAnswered(byPageAt: handoff.source.url)
                    // An open coach names the page it saved; this path's item id stays inside the import (#5837).
                    if ShareSetupWatch.shared.isCoachOpen {
                        // A share-extension page keeps its address in the source reference, not the source URL (Test Desk, #5626).
                        let address = handoff.source.url
                        ShareSetupWatch.shared.itemsArrived(
                            libraryItems.filter { $0.sourceURL == address || $0.sourceReference == address }.map(\.id))
                    }
                    try? await Self.offMain { try handoffStore.deletePayload(payloadID: payloadID) }
                    if hadSession { diagnostics["lastBrowserTextPayloadCleanup"] = "imported_without_session_replacement" }
                }
            } catch Gate5BrowserTextHandoffStoreError.missingPayload(let payloadID) {
                diagnostics["lastBrowserTextPayloadCleanup"] = "already_consumed:\(payloadID)"
            } catch {
                postImportBanner(about: ["text:" + payloadID]) { [weak self] in self?.reportFailure(error, context: "Browser text import failed") }
            }
        }
    }

    /// The side effects of `reportPendingHandoffsAdded` without its banner, for items the first-run card showed (#5626).
    func settleArrivalItems(_ itemIds: [String], outcomes: [String: ImportOutcome]) {
        var seen = Set<String>()
        let unique = itemIds.filter { seen.insert($0).inserted }
        settleSafariOfferAfterShare(addedItemCount: unique.count)
        for itemId in unique where (outcomes[itemId] ?? .added) == .added { startPublicSourceCheck(itemId: itemId) }
    }

    /// Runs a handoff-folder read or write off the main thread; the folder is shared with the share extension, so
    /// any of these can wait on it (#2510).
    nonisolated static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try work() }.value
    }

    private func importPendingHandoffsAsync() async {
        // A request made while a drain runs (Retry, a link opened) makes it go round once more; before, it was
        // dropped and the "queued" banner was false (#2136).
        guard pendingHandoffDrainGate.request() else { return }
        repeat {
            await drainPendingHandoffsOnce()
        } while pendingHandoffDrainGate.finishPass() != nil
        refreshImportInbox() // before the link lists, so a failed share shows in the inbox while a long arrival runs
        // Link lists the Shortcuts action saved (#4683). After the share pass has released its gate, so a long list never
        // holds up a Safari share.
        await drainLinkListHandoffs()
        // Several files shared at once (#6406), imported as a several-file pick from Files, once the link lists have let
        // go of the import slot.
        await importSharedFileBatches()
    }

    /// PDFs no hand-off names and half-copied packets an interrupted share left in the App Group (#6530), swept off the
    /// main thread before the pass reads the records. The rule, and what it never touches, is `ShareHandoffLeftovers`.
    private func sweepShareHandoffLeftovers() async {
        guard let links = try? resolvedSourceLinkHandoffStore() else { return }
        let packets = try? SpokenMarginsPackageHandoffStore.appGroup().packageDirectoryURL
        let swept = try? await Self.offMain {
            ShareHandoffLeftovers.sweepUnnamedPDFFolders(in: links.pdfHandoffsDirectory, namedIn: links.handoffRecordDirectories)
                + (packets.map { ShareHandoffLeftovers.sweepStagedPackets(in: $0) } ?? 0)
        }
        if let swept, swept > 0 { diagnostics["shareHandoffLeftoversSwept"] = "\(swept)" }
    }

    private func drainPendingHandoffsOnce() async {
        do {
            try await consumePendingSpokenMarginsPackageHandoffs(
                from: SpokenMarginsPackageHandoffStore.appGroup()
            )
        } catch {
            diagnostics["pendingSpokenMarginsPackageImport"] = "unavailable:\(SafeErrorText.describe(error))"
        }
        await sweepShareHandoffLeftovers()
        var addedItemIds: [String] = []
        // What each shared file or PDF was to the items already here (#5523, #6970), for its banner.
        var importOutcomes: [String: ImportOutcome] = [:]
        var failedSharedArticles = 0
        var transcriptRefusals: [TranscriptImportMessage] = []
        var audioRefusals: [(fileName: String, error: Error)] = []
        // A private Google Doc shared from another app (#2998): dropped, not kept, with Show how for the copy steps.
        var privateGoogleDoc: URL?
        // The failure goes last, so a success banner for another share in the same drain can't cover it.
        // The handoff ids the first-run arrival was told about this pass, and the failures' ids for their banners (#5626).
        var arrivalListed: [String] = []
        var failedArticleIds: [String] = []
        var transcriptRefusalIds: [String] = []
        var audioRefusalIds: [String] = []
        var privateGoogleDocId: String?
        defer {
            firstRunArrivalSink?.arrivalEndPass(listed: arrivalListed, settled: [])
            let (added, outcomes) = (addedItemIds, importOutcomes)
            if ShareSetupWatch.shared.isCoachOpen {
                // An open "Save pages from Safari" coach is the confirmation; its Saved state names the page (#5837).
                ShareSetupWatch.shared.itemsArrived(added)
            } else if !added.isEmpty {
                // The card said it; what the banner's call does besides the banner still happens (#3449, #5892).
                postImportBanner(about: added, dropped: { [weak self] in self?.settleArrivalItems(added, outcomes: outcomes) }) { [weak self] in
                    self?.reportPendingHandoffsAdded(itemIds: added, outcomes: outcomes)
                }
            }
            let (failedCount, transcripts, audio, doc) = (failedSharedArticles, transcriptRefusals, audioRefusals, privateGoogleDoc)
            if failedCount > 0 { postImportBanner(about: failedArticleIds) { [weak self] in self?.announceFailedSharedArticles(count: failedCount) } }
            if !transcripts.isEmpty { postImportBanner(about: transcriptRefusalIds) { [weak self] in self?.reportTranscriptHandoffRefusals(transcripts) } }
            if !audio.isEmpty { postImportBanner(about: audioRefusalIds) { [weak self] in self?.reportSharedAudioRefusals(audio) } }
            // Show how is the only way to the copy steps (the payload is deleted), so the card never stands in for it.
            if let doc {
                postImportBanner(about: privateGoogleDocId.map { [$0] } ?? [], carriesOwnAction: true) { [weak self] in self?.reportPrivateGoogleDoc(doc) }
            }
        }

        do {
            let handoffStore = try resolvedSourceLinkHandoffStore()
            // What the share extension did with the last share (#5338): the route, what each representation yielded and
            // the handoff id, which matches the `pending…Payload:<id>` result below. Read on every drain, so it is in an
            // export made after a relaunch too.
            let root = handoffStore.rootDirectory
            let lastShare = try await Self.offMain { ShareExtensionShareRecord.load(fromAppGroupRoot: root) }
            if let lastShare { diagnostics["lastShareExtension"] = lastShare.diagnosticValue }
            let allListed = try await Self.offMain { try handoffStore.pendingPayloads() }
            // A Google Doc link the share card may still swap for its Word file waits, so the Doc is added once (#6529).
            let now = Date()
            let held = try await Self.offMain { GoogleDocShareHoldTimer.held(allListed, store: handoffStore, now: now) }
            let listing = allListed.filter { held[$0.id] == nil }
            if let soonest = held.values.min() {
                diagnostics["pendingSourceLinkPayloadsHeldForGoogleDoc"] = "\(held.count)"
                GoogleDocShareHoldTimer.shared.drain(at: soonest) { [weak self] in self?.importPendingSourceLinkHandoffs() }
            }
            let payloadIDs = listing.map(\.id)
            diagnostics["pendingSourceLinkPayloads"] = "\(payloadIDs.count)"
            let linkIds = payloadIDs.map { "link:" + $0 }
            arrivalListed += linkIds
            firstRunArrivalSink?.arrivalListed(linkIds, fileDates: Self.arrivalFileDates(listing, prefix: "link:"))
            // Started here so a failure below can be told apart: offline waits, online with a missing host fails (#5640).
            connectivity.start()
            // A connection failure leaves the link pending for the next activation or the network's
            // return; anything else is quarantined and the listener is told (#1546). With the device online, a host
            // that can't be found, or a link that keeps failing to connect, is quarantined too (#5640).
            let report = await PendingHandoffDrain.run(
                payloadIDs: payloadIDs,
                importPayload: { payloadID in
                    let handoff = try await Self.offMain { try handoffStore.handoff(payloadID: payloadID) }
                    self.firstRunArrivalSink?.arrivalReading("link:" + payloadID, sourceURL: handoff.inputURL, title: nil)
                    // A shared quote link opens as a tapped one does, never as a web page (#6922).
                    if let shared = URL(string: handoff.inputURL.trimmingCharacters(in: .whitespacesAndNewlines)),
                       let quoteLink = PasteIntake.quoteLinkURL(shared) {
                        self.openQuoteLink(quoteLink)
                        return
                    }
                    var outcome = ImportOutcome.added
                    if let itemId = try await self.importSourceLinkInBackground(handoff, onOutcome: { outcome = $0 }) {
                        // As for shared text below: a second share in the same drain is not "already here".
                        if outcome != .added, !addedItemIds.contains(itemId) { importOutcomes[itemId] = outcome }
                        addedItemIds.append(itemId)
                        self.firstRunArrivalSink?.arrivalAdded("link:" + payloadID, itemId: itemId)
                    }
                },
                deletePayload: { id in try await Self.offMain { try handoffStore.deletePayload(payloadID: id) } },
                quarantine: { id, reason in try await Self.offMain { try handoffStore.quarantine(payloadID: id, reason: reason) } },
                storeOutcome: Self.sourceLinkStoreOutcome,
                network: { self.pendingHandoffNetworkState },
                onlineFailures: pendingHandoffOnlineFailures,
                record: { self.diagnostics["pendingSourceLinkPayload:\($0)"] = $1.diagnosticValue },
                // A share-sheet link ticks "Save pages from Safari" when it is read, even if it waits or fails (#5837).
                arrival: { id in
                    (try? await Self.offMain { try handoffStore.handoff(payloadID: id) }).map { .sourceLink(surface: $0.sourceSurface) }
                },
                onShareSetupSeen: { self.noteShareSetupSeen(payloadID: $0) }
            )
            noteSourceLinkDrain(report)
            privateGoogleDoc = report.privateGoogleDocs.last.flatMap(URL.init(string:))
            privateGoogleDocId = noteSourceLinkArrival(report)
        } catch {
            diagnostics["pendingSourceLinkImport"] = "unavailable:\(SafeErrorText.describe(error))"
        }

        do {
            let handoffStore = try resolvedBrowserTextHandoffStore()
            let listing = try await Self.offMain { try handoffStore.pendingPayloads() }
            let payloadIDs = listing.map(\.id)
            diagnostics["pendingBrowserTextPayloads"] = "\(payloadIDs.count)"
            let textIds = payloadIDs.filter { !browserTextPayloadsInFlight.contains($0) }.map { "text:" + $0 }
            arrivalListed += textIds
            firstRunArrivalSink?.arrivalListed(textIds, fileDates: Self.arrivalFileDates(listing, prefix: "text:"))
            for payloadID in payloadIDs {
                guard browserTextPayloadsInFlight.insert(payloadID).inserted else { continue }
                defer { browserTextPayloadsInFlight.remove(payloadID) }
                let arrivalId = "text:" + payloadID
                do {
                    let handoff = try await Self.offMain { try handoffStore.handoff(payloadID: payloadID) }
                    noteShareSetupSeen(payloadID: payloadID) // every page-text handoff comes from the share sheet (#5837)
                    firstRunArrivalSink?.arrivalReading(arrivalId, sourceURL: handoff.source.url, title: handoff.source.title)
                    // A shared .txt that reads as a meeting transcript becomes a transcript item (#2997).
                    // A store that can't be written to is not an answer: the payload stays for the next drain, as a shared
                    // transcript file does, instead of going to the Import Inbox.
                    let route: SharedTextFileRoute
                    do { route = try await routeSharedTextFile(handoff) } catch {
                        diagnostics["pendingBrowserTextPayload:\(payloadID)"] = "kept:\(SafeErrorText.describe(error))"
                        continue
                    }
                    switch route {
                    case .transcript(let itemId):
                        addedItemIds.append(itemId)
                        firstRunArrivalSink?.arrivalAdded(arrivalId, itemId: itemId)
                    case .refused(let message):
                        transcriptRefusals.append(message)
                        transcriptRefusalIds.append(arrivalId)
                        firstRunArrivalSink?.arrivalFailed(
                            arrivalId, reason: ListenerErrorText.message(for: message), refusal: transcriptRefusalBannerText([message]))
                    case .ordinary:
                        let addedId: String
                        let outcome: ImportOutcome
                        switch await paperInstead(of: handoff) { // a paper's page shared from Safari (#7201)
                        case .paper(let itemId, let found):
                            (addedId, outcome) = (itemId, found)
                        case .page(let page):
                            // The item write keeps its label; the Library read after it runs off the main thread (#2256).
                            let imported = try hangTelemetry.labels.scoped("pendingBrowserTextImport") {
                                try browserTextImportEngine().importBrowserTextInBackgroundWithOutcome(Self.sanitizedBrowserTextHandoff(page))
                            }
                            addedId = try await finishBackgroundBrowserTextImportOffMain(imported.item, handoff: page)
                            outcome = imported.outcome
                            PageOnlyPaperAdds.note(addedId, text: page.text)
                        }
                        // The same file shared twice in one drain was added by its first share: the second is not "already here".
                        if outcome != .added, !addedItemIds.contains(addedId) { importOutcomes[addedId] = outcome }
                        addedItemIds.append(addedId)
                        firstRunArrivalSink?.arrivalAdded(arrivalId, itemId: addedId)
                        await removeFailedSharesAnswered(byPageAt: handoff.source.url)
                    }
                    try await Self.offMain { try handoffStore.deletePayload(payloadID: payloadID) }
                    diagnostics["pendingBrowserTextPayload:\(payloadID)"] = "imported"
                } catch Gate5BrowserTextHandoffStoreError.invalidPayload {
                    try? await Self.offMain { try handoffStore.deletePayload(payloadID: payloadID) }
                    diagnostics["pendingBrowserTextPayload:\(payloadID)"] = "deleted_invalid_payload"
                } catch Gate5BrowserTextHandoffStoreError.missingPayload {
                    diagnostics["pendingBrowserTextPayload:\(payloadID)"] = "missing"
                } catch {
                    // Announced only once it sits in the Import Inbox: a payload that can't be quarantined stays
                    // pending, and announcing it would repeat the banner on every drain with nothing behind "See why".
                    do {
                        try await Self.offMain { try handoffStore.quarantine(payloadID: payloadID, reason: error.localizedDescription) }
                        diagnostics["pendingBrowserTextPayload:\(payloadID)"] = "quarantined:\(SafeErrorText.describe(error))"
                        failedSharedArticles += 1
                        failedArticleIds.append(arrivalId)
                        firstRunArrivalSink?.arrivalFailed(arrivalId, reason: ListenerErrorText.message(for: error), refusal: nil)
                    } catch {
                        diagnostics["pendingBrowserTextPayload:\(payloadID)"] = "quarantine_failed:\(SafeErrorText.describe(error))"
                    }
                }
            }
        } catch {
            diagnostics["pendingBrowserTextImport"] = "unavailable:\(SafeErrorText.describe(error))"
        }

        // Transcript files the share extension copied unread (.vtt, .srt, .docx), imported through the one transcript rule.
        let transcripts = await drainTranscriptHandoffs()
        addedItemIds.append(contentsOf: transcripts.addedItemIds)
        transcriptRefusals.append(contentsOf: transcripts.refusals)
        // These two report items and refusals, not handoff ids: their items join the arrival as they come (#5626).
        for itemId in transcripts.addedItemIds { firstRunArrivalSink?.arrivalAdded("item:" + itemId, itemId: itemId) }
        for refusal in transcripts.refusals {
            let id = "transcript:\(UUID().uuidString)"
            transcriptRefusalIds.append(id)
            firstRunArrivalSink?.arrivalFailed(id, reason: ListenerErrorText.message(for: refusal), refusal: transcriptRefusalBannerText([refusal]))
        }

        // MP3, M4A and M4B files the share extension copied unread, imported as a pick from Files is (#5683).
        let audio = await drainSharedAudioHandoffs()
        addedItemIds.append(contentsOf: audio.addedItemIds)
        audioRefusals.append(contentsOf: audio.refusals)
        for itemId in audio.addedItemIds { firstRunArrivalSink?.arrivalAdded("item:" + itemId, itemId: itemId) }
        for refusal in audio.refusals {
            let id = "audio:" + refusal.fileName
            audioRefusalIds.append(id)
            firstRunArrivalSink?.arrivalFailed(
                id, reason: ListenerErrorText.message(for: refusal.error), refusal: Self.sharedAudioRefusalText([refusal]))
        }
    }

    /// A store listing's file dates under the arrival's ids: the card is the newest by them (#5626).
    private nonisolated static func arrivalFileDates(_ listing: [(id: String, fileDate: Date)], prefix: String) -> [String: Date] {
        Dictionary(listing.map { (prefix + $0.id, $0.fileDate) }, uniquingKeysWith: { _, last in last })
    }

    /// A share from the share sheet was read: "Save pages from Safari" is done (#5836's row ticks, the article sheet's
    /// button goes), and an open coach turns to Saved (#5837).
    private func noteShareSetupSeen(payloadID: String) {
        markOnboardingSteps([.savedFromShareSheet])
        ShareSetupWatch.shared.arrivalSeen(payloadID: payloadID)
    }

    /// The network as the pending-link drain sees it: unknown until the monitor's first report (#5640).
    private var pendingHandoffNetworkState: PendingHandoffNetworkState {
        guard connectivity.hasReported else { return .unknown }
        return connectivity.isOffline ? .offline : .online
    }

    private nonisolated static func sourceLinkStoreOutcome(_ error: any Error) -> PendingHandoffOutcome? {
        switch error as? SourceLinkHandoffStoreError {
        case .invalidPayload: return .deletedInvalidPayload
        case .missingPayload: return .missing
        case .appGroupUnavailable, nil: return nil
        }
    }

    /// Shows the waiting count, retries when the network returns, and says when a link failed for good.
    private func noteSourceLinkDrain(_ report: PendingHandoffDrain.Report) {
        sourceLinksWaitingForNetwork = report.waitingCount
        diagnostics["pendingSourceLinkPayloadsWaitingForNetwork"] = "\(report.waitingCount)"
        pendingHandoffNetworkRetry.update(
            waitingCount: report.waitingCount,
            undecidedCount: report.undecidedWaitingCount,
            connectivity: connectivity
        ) { [weak self] in
            self?.importPendingSourceLinkHandoffs()
        }
        let failures = report.announcedFailures
        guard let first = failures.first else { return }
        let lead = failures.count == 1 ? "A shared link couldn't be imported" : "\(failures.count) shared links couldn't be imported"
        let reason = first.hasSuffix(".") ? first : first + "."
        let failedIds = report.outcomes.compactMap { entry -> String? in
            if case .quarantined = entry.outcome { return "link:" + entry.id } else { return nil }
        }
        postImportBanner(about: failedIds) { [weak self] in self?.reportFailure(
            "\(lead): \(reason) Retry or remove it in Settings, Import Inbox.",
            action: UserFeedbackEvent.Action(
                title: "See why",
                accessibilityLabel: "See why the shared \(failures.count == 1 ? "link" : "links") couldn't be imported",
                identifier: "feedback.sharedLinkFailed.seeWhy",
                perform: { [weak self] in self?.openImportInbox() }
            )
        ) }
    }

    /// Tells the first-run arrival what the link drain did with each link (#5626); returns a private Google Doc's id,
    /// for its banner.
    private func noteSourceLinkArrival(_ report: PendingHandoffDrain.Report) -> String? {
        var privateDocId: String?
        for (id, outcome) in report.outcomes {
            let arrivalId = "link:" + id
            switch outcome {
            case .waitingForNetwork: firstRunArrivalSink?.arrivalWaiting(arrivalId)
            case .quarantined(let reason), .notPlayable(let reason): firstRunArrivalSink?.arrivalFailed(arrivalId, reason: reason, refusal: nil)
            case .needsSignIn(let documentURL):
                privateDocId = arrivalId
                firstRunArrivalSink?.arrivalFailed(
                    arrivalId, reason: ListenerErrorText.message(for: GoogleDocNeedsSignInError(documentURL: documentURL)),
                    refusal: GoogleDocImport.privateMessage)
            case .imported, .deletedInvalidPayload, .missing: break // an import is told as it lands; the rest drop at the pass's end
            }
        }
        return privateDocId
    }
}
