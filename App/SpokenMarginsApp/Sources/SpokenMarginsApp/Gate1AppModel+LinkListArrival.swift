import Foundation
import SessionKit
import SessionKitSharing

// A link list from the listener's own AI reaches the app (#4683, Design section 2f). Four entries lead here: the Quick
// Folder (on its own, or tapped), Paste & go, and the handoff folder. `LinkListArrivalPlan` in SessionKit decides what a
// list means (its key, the links to add, the shows to suggest, the banner); this file runs it. Kept out of
// Gate1AppModel.swift.
extension Gate1AppModel {
    static let linkListOfflinePasteMessage = "You're offline. Paste it again when you're connected."

    /// How one arrival ended, for the route that ran it.
    struct LinkListArrivalResult {
        /// False when nothing was tried, so no try is counted: the phone was offline, or another import was running.
        var attempted: Bool
        /// Why nothing was tried, when `attempted` is false.
        var notTried: NotTried?
        /// No link failed. Entries the list itself got wrong (not https) never land and don't count.
        var allLanded: Bool
        /// Something reached the listener: an item was added or a show was suggested.
        var changedAnything: Bool
        /// What the listener is told. Nil when the import already reported its own failure.
        var message: String?
        var kind: LibraryCollectionImport.Summary.Kind?
        /// A list of follows only that left a named collection waiting (#5474): a foreground paste opens its preview at
        /// once instead of a banner. Nil for every other list, and for a list that also added items.
        var aiListKey: String? = nil
        /// The Library collection a titled list made or added to (#5604), so Your AI's brief can show "In your Library".
        var collectionID: String? = nil

        enum NotTried { case offline, busy }

        static func skipped(_ reason: NotTried) -> LinkListArrivalResult {
            LinkListArrivalResult(attempted: false, notTried: reason, allLanded: false, changedAnything: false, message: nil, kind: nil)
        }
    }

    /// The `FeedURLKey`s of the shows the listener follows, so a suggestion for one is dropped.
    var followedFeedKeys: Set<String> {
        Set(feedSubscriptions.compactMap { FeedURLKey.make($0.source.canonicalURL) })
    }

    /// One arrival at a time (2f, item 1). An entry checks this once, before it starts, and then holds
    /// `sourceImportTask` for its whole run; `runLinkListArrival` never checks again, so an entry's own task doesn't block itself.
    var linkListArrivalIsBusy: Bool {
        sourceImportTask != nil || libraryCollections.importCapture != nil
    }

    /// The follow entries of a list go to the shows the listener's AI suggested; none is followed. Returns how many are new.
    /// A list that names a collection (`followList`, #5474) waits as that collection on Following instead, and all its
    /// shows count.
    @discardableResult
    func suggestShows(from list: LinkListFile) -> Int {
        let key = LinkListArrivalPlan.key(for: list)
        if let waiting = AIFollowLists.WaitingList.make(list: list, key: key, arrivedAt: Date()) {
            aiFollowListsModel.merge(waiting)
            return waiting.shows.count
        }
        let urls = list.entries.filter(\.follow).map(\.url)
        guard !urls.isEmpty else { return 0 }
        return aiFollowSuggestionsModel.merge(
            urls: urls, listKey: key, listTitle: list.title, followed: followedFeedKeys).count
    }

    /// What Undo needs to know, and the one tap it allows.
    final class LinkListArrivalUndo {
        let key: String
        let title: String?
        /// The Quick Folder file this list came from, so Undo can stop its retries.
        let quickFolderFileID: String?
        /// The saved handoff file (the Shortcuts action's list) this list came from, so Undo can remove it and its retry count.
        let handoffEntry: LinkListHandoffFolder.Entry?
        /// The shows this arrival newly suggested, so Undo takes back those and no earlier arrival's.
        let suggestedURLs: [String]
        /// The named collection this arrival left waiting (#5474), which Undo takes back too.
        var waitingListKey: String?
        let collectionID: String?
        let addedItemIDs: [String]
        let libraryBefore: Set<String>
        var isUsed = false

        init(key: String, title: String?, quickFolderFileID: String?, handoffEntry: LinkListHandoffFolder.Entry? = nil, suggestedURLs: [String], collectionID: String?, addedItemIDs: [String], libraryBefore: Set<String>) {
            self.key = key
            self.title = title
            self.quickFolderFileID = quickFolderFileID
            self.handoffEntry = handoffEntry
            self.suggestedURLs = suggestedURLs
            self.collectionID = collectionID
            self.addedItemIDs = addedItemIDs
            self.libraryBefore = libraryBefore
        }
    }

    /// Runs one list through the arrival and tells the listener how it went. The caller holds the gate
    /// (`linkListArrivalIsBusy` was false when it started and it set `sourceImportTask`).
    ///
    /// - Nothing starts playing, the play queue is not changed and nothing is followed.
    /// - Offline: nothing is attempted and nothing is counted.
    /// - A titled list is one collection, named by its key, so the same list by two routes, or twice, is one collection
    ///   (the second arrival is a re-pick: it adds only what failed before).
    /// - An untitled list is loose items.
    /// - Parameter showsOwnArrival: the surface that pasted the list shows "In your Library" itself (Your AI's brief,
    ///   #5604), so a list that only filled a Library collection shows no banner (#5402).
    @discardableResult
    func runLinkListArrival(
        _ list: LinkListFile, route: LinkListArrivalPlan.Route, quickFolderFileID: String? = nil, handoffEntry: LinkListHandoffFolder.Entry? = nil,
        showsOwnArrival: Bool = false
    ) async -> LinkListArrivalResult {
        // A reply for one item that came back the long way (iOS ended the app during the chat, #5475): Find the good parts
        // opens on Preview for its item. An item not in the Library yet goes through the arrival, and its stops wait.
        if let reply = list.stopReply, reply.isPerItemReply(listTitle: list.title, listEntryCount: list.entries.count),
           await openGoodPartsPreview(reply: reply, preferredItemId: nil) {
            AIReplyExpectation.end()
            return LinkListArrivalResult(attempted: true, notTried: nil, allLanded: true, changedAnything: false, message: nil, kind: nil)
        }
        let plan = LinkListArrivalPlan.make(list: list, followedFeedKeys: followedFeedKeys, isOffline: connectivity.isOffline)
        guard plan.attempt == .attempt else { return .skipped(.offline) }
        // The entry checked the gate before it started, but a Files folder import can begin while it waited on a file read;
        // never take over its capture, and never count this as a failed try.
        guard libraryCollections.importCapture == nil else { return .skipped(.busy) }

        let libraryBefore = Set(libraryItems.map(\.id))
        let steps = route.onboardingSteps
        var base: LibraryCollectionImport.Summary?
        var addedItemIDs: [String] = []
        var collectionID: String?
        var collectionIsNew = false
        var failed = 0
        var importAlreadyReported = false
        var collectionDeleted = false
        if plan.hasLinks {
            if let title = plan.title {
                if let result = await importLinkListAsCollection(
                    key: plan.key, list: plan.itemList, title: title, reportsBanner: false, onboarding: steps) {
                    base = result.summary
                    addedItemIDs = result.addedItemIDs
                    collectionID = result.collectionID
                    collectionIsNew = result.isNew
                    failed = result.failed
                    collectionDeleted = result.deleted
                } else {
                    // Refused, deleted while it filled, or the collection couldn't be saved: it said why itself where it could.
                    importAlreadyReported = true
                    failed = plan.links.count
                }
            } else {
                let loose = await importLooseLinkList(plan.itemList, onboarding: steps)
                base = loose.summary
                addedItemIDs = loose.addedItemIDs
                failed = loose.failed
            }
        }
        let suggestedURLs = plan.followURLs.isEmpty ? [] : aiFollowSuggestionsModel.merge(
            urls: plan.followURLs, listKey: plan.key, listTitle: plan.title, followed: followedFeedKeys)
        // A named collection waits on Following, new or replacing one, and counts as a change like a suggestion (#5474).
        if let waiting = plan.followList { aiFollowListsModel.merge(waiting) }
        let suggested = suggestedURLs.count + (plan.followList?.shows.count ?? 0)

        let madeItems = addedItemIDs.contains { !libraryBefore.contains($0) }
        // A list arrived by some route: the app no longer expects a reply from the listener's AI (#5472, Design 2c).
        AIReplyExpectation.end()
        if suggested > 0 { markOnboardingSteps(steps) }
        // The listener deleted the collection while it filled: their choice, not a failure. The items that landed are in the
        // Library, nothing is retried, and no banner offers to undo what they already undid.
        guard !collectionDeleted else {
            LinkListArrivalRecord(title: plan.title, date: Date()).save()
            return LinkListArrivalResult(
                attempted: true, notTried: nil, allLanded: true, changedAnything: true, message: nil, kind: nil)
        }
        guard !importAlreadyReported else {
            // Every attempted arrival is recorded, a failure too, so Your AI's Last list says how it went (#5472).
            LinkListArrivalRecord(title: plan.title, date: Date(), summary: LinkListArrivalPlan.failedImportSummary(suggested: suggested)).save()
            return LinkListArrivalResult(
                attempted: true, notTried: nil, allLanded: false, changedAnything: suggested > 0, message: nil, kind: nil)
        }
        var banner = LinkListArrivalPlan.banner(
            base: base, suggested: suggestedURLs.count, madeItems: madeItems, isTitled: plan.isTitled, collectionIsNew: collectionIsNew,
            mentionsFollowing: true) // Following's "Suggested by your AI" row shows them
        if let waiting = plan.followList {
            banner = LinkListArrivalPlan.banner(waiting: waiting, itemsBanner: base == nil ? nil : banner)
        }
        // The list's stops (#5475) go on the items its links name, after the items are in; the line says so.
        if let reply = list.stopReply, reply.stopCount > 0 {
            if let suffix = await attachArrivalStops(reply) {
                // A list of stops alone has no other line to add them to.
                if base == nil, suggested == 0 { banner.message = suffix.trimmingCharacters(in: .whitespaces) } else { banner.message += suffix }
                if banner.kind == .failure, failed == 0 { banner.kind = .success }
            } else if base == nil, suggested == 0 {
                // Stops for something brought in whose title names no Library item (or two): say so, never a line about shows.
                banner.message = StopLayerPlan.unknownItemMessage
                banner.kind = .failure
                banner.offersUndo = false
            }
            placePendingStopsInBackground() // stops an earlier list left waiting, now that more text may be in
        }
        // Follows only, pasted in the foreground: the collection's preview opens and says what came in, so no banner sits
        // behind it (#5402). The Quick Folder, Shortcuts and the handoff folder show the banner with Review instead.
        let opensPreview = plan.followList != nil && base == nil && route == .pasteAndGo
        // Saved on every attempted arrival with its banner's words (#5472, Design 2a), not only when something was made.
        LinkListArrivalRecord(title: plan.title, date: Date(), summary: banner.message).save()
        let result = LinkListArrivalResult(
            attempted: true, notTried: nil, allLanded: failed == 0, changedAnything: madeItems || suggested > 0,
            message: banner.message, kind: banner.kind, aiListKey: opensPreview ? plan.followList?.key : nil,
            collectionID: collectionID)
        // Your AI's brief shows a filled Library collection on its own page, so no banner says it twice (#5604). Only a
        // clean success: a warning (some links failed) keeps its banner and its Undo.
        let briefShowsIt = showsOwnArrival && route == .pasteAndGo && collectionID != nil && plan.followList == nil
            && suggestedURLs.isEmpty && banner.kind == .success
        // Paste & go says a failure under its own bar; every other route, and every success, is a banner.
        if !opensPreview, !briefShowsIt, banner.kind != .failure || route != .pasteAndGo {
            let undo = banner.offersUndo
                ? LinkListArrivalUndo(key: plan.key, title: plan.title, quickFolderFileID: quickFolderFileID, handoffEntry: handoffEntry, suggestedURLs: suggestedURLs, collectionID: collectionID,
                                      addedItemIDs: addedItemIDs, libraryBefore: libraryBefore)
                : nil
            undo?.waitingListKey = plan.followList?.key
            presentLinkListBanner(banner, undo: undo)
        }
        return result
    }

    private func presentLinkListBanner(_ banner: LinkListArrivalPlan.Banner, undo: LinkListArrivalUndo?) {
        var action = undo.map { undo in
            UserFeedbackEvent.Action(
                title: "Undo",
                accessibilityLabel: undo.title.map { "Undo adding \($0)" } ?? "Undo adding your list",
                identifier: "linkList.undo.button",
                perform: { [weak self] in self?.undoLinkListArrival(undo) })
        }
        // A named collection waiting with no items to undo: Review opens its preview (#5474).
        if action == nil, let key = banner.reviewKey {
            action = UserFeedbackEvent.Action(
                title: "Review",
                accessibilityLabel: "Review the collection from your AI",
                identifier: "linkList.review.button",
                perform: { [weak self] in self?.reviewAIFollowList(key) })
        }
        switch banner.kind {
        case .success: reportConfirmation(banner.message, action: action)
        case .warning: reportWarning(banner.message, action: action)
        case .failure: reportFailure(banner.message)
        }
    }

    /// Undo of an arrival (2f, item 8): the items this arrival made go to Recently Deleted, which shows its own banner and
    /// its own Undo; a titled list's collection then goes quietly, and so do that list's suggestions. Items that were
    /// already in the Library stay, with their progress and Margins, and so does the item that is playing. Used up by
    /// the first tap. Refused, with nothing changed, while a Margin is recording.
    func undoLinkListArrival(_ undo: LinkListArrivalUndo) {
        guard !undo.isUsed else { return }
        guard !rejectNavigationOrSessionMutationWhileRecording("undo_link_list") else { return }
        undo.isUsed = true
        // A list the listener took back waits on Following for a tap; nothing tries it again on its own (#4274).
        if let fileID = undo.quickFolderFileID {
            linkListArrival.hold(fileID)
        }
        // The same for a saved Shortcuts list: its file and its count go now, so the next foreground doesn't add it back.
        // Removed off the main actor, and a relaunch finds nothing to retry.
        if let entry = undo.handoffEntry {
            linkListArrival.handoffRetry.clear(entry.id)
            linkListArrival.holdHandoff(entry.id)
            if let folder = try? resolvedLinkListHandoffFolder() {
                Task.detached(priority: .userInitiated) { folder.remove(entry) }
            }
        }
        aiFollowSuggestionsModel.remove(urls: undo.suggestedURLs)
        if let key = undo.waitingListKey { _ = aiFollowListsModel.remove(key: key) }
        let newItemIDs = LinkListArrivalPlan.undoItemIDs(
            added: undo.addedItemIDs, libraryBefore: undo.libraryBefore, playing: snapshot.itemId)
        if !newItemIDs.isEmpty { moveItemsToTrash(newItemIDs) }
        if let collectionID = undo.collectionID {
            Task { @MainActor [weak self] in await self?.deleteCollection(collectionID: collectionID, quiet: true) }
        }
    }

    // MARK: - Paste & go

    /// Reads a pasted reply off the main actor and gives its list to the arrival. Paste & go's bar watches its own read
    /// in `linkListArrival.read`. The caller has checked `classifyPaste` and the gate.
    func beginPastedLinkList(_ text: String, html: String?, startSession: Bool) {
        let readID = linkListArrival.beginRead(.pasteAndGo)
        sourceImportTask = Task { [weak self] in
            // `readPaste` also refuses a JSON list that lost its format line, so it is never read aloud (#5472).
            let recognition = await Task.detached(priority: .userInitiated) { LinkListText.readPaste(text) }.value
            guard let self else { return }
            switch recognition {
            case .notALinkList:
                // The marker was only in prose around something else: the text goes the way it always did.
                self.sourceImportTask = nil
                // The add itself runs on the main actor; the label lets the hang probe name it, as Paste & go's own does.
                self.hangTelemetry.labels.scoped("pasteAndGo") {
                    self.finishPastedTextThatIsNotAList(text, html: html, startSession: startSession, readID: readID)
                }
            case .rejected(let message):
                self.sourceImportTask = nil
                self.linkListArrival.finishRead(readID, .refused(message))
            case .linkList(let list):
                await self.runPastedLinkList(list, readID: readID)
            }
        }
    }

    /// Runs a pasted list through the arrival and ends read `readID` with its result, for the surface that started it.
    /// The caller holds `sourceImportTask`; this releases it.
    func runPastedLinkList(_ list: LinkListFile, readID: Int, showsOwnArrival: Bool = false) async {
        let result = await runLinkListArrival(list, route: .pasteAndGo, showsOwnArrival: showsOwnArrival)
        sourceImportTask = nil
        let outcome: LinkListArrivalState.Phase
        // Ask the surface to open the collection only while it still waits; opening it warns if another preview is following.
        let aiListKey = result.aiListKey.flatMap { aiFollowListsModel.list(key: $0) == nil ? nil : $0 }
        if !result.attempted {
            outcome = .refused(result.notTried == .busy ? Self.collectionImportBusyMessage : Self.linkListOfflinePasteMessage)
        } else if let message = result.message, result.kind == .failure {
            outcome = .refused(message)
        } else if result.message == nil, !result.changedAnything {
            // The import said why itself (a banner); the sheet stays open.
            outcome = .refused(Self.nothingAddedFromListMessage)
        } else {
            outcome = .added
        }
        linkListArrival.finishRead(readID, outcome, aiListKey: outcome == .added ? aiListKey : nil,
                                   collectionID: outcome == .added ? result.collectionID : nil)
    }

    static let nothingAddedFromListMessage = LinkListArrivalPlan.nothingAddedMessage

    // MARK: - A reply from the listener's AI, on the Library card or the Your AI screen (#5472, Design 2c)

    /// A Paste on the Library's copied-link card (`.card`) or on Your AI's "Paste your AI's reply" row (`.yourAI`).
    /// Both decide through `ClipboardLinkOffer.pasteResult(for:surface:)`: a list goes to the arrival, a single link is
    /// added only from the card, and text is never added from either. The surface follows its own read in
    /// `linkListArrival.read`, as Paste & go's bar does.
    /// - Parameter showsOwnArrival: Your AI's brief shows "In your Library" itself (#5604), so a list that only fills a
    ///   Library collection shows no banner.
    func pasteAIReply(_ content: String?, surface: ClipboardLinkOffer.Surface, showsOwnArrival: Bool = false) -> PasteAndGoOutcome {
        let result = ClipboardLinkOffer.pasteResult(for: content, surface: surface)
        switch result {
        case .linkList(let text), .maybeUnmarkedList(let text):
            guard !linkListArrivalIsBusy else { return .notAdded(Self.collectionImportBusyMessage) }
            beginAIReply(text, surface: surface, showsOwnArrival: showsOwnArrival)
            return .readingLinkList
        case .aiRules(let text):
            guard !linkListArrivalIsBusy else { return .notAdded(Self.collectionImportBusyMessage) }
            beginAIRulesReply(text, surface: LinkListPasteRead.Surface(surface))
            return .readingLinkList
        case .link(let url):
            return pasteAndGoWithoutLinkList(url.absoluteString)
        case .assistantPrompt, .notALink, .nothingPasted:
            return .notAdded(result.message(on: surface) ?? YourAIWords.notAList)
        }
    }

    /// Reads a reply off the main actor (it can be up to 1 MB) and runs its list. Text that holds no list is refused with
    /// the surface's words; only the card adds a single link found that way.
    private func beginAIReply(_ text: String, surface: ClipboardLinkOffer.Surface, showsOwnArrival: Bool) {
        let readID = linkListArrival.beginRead(LinkListPasteRead.Surface(surface))
        sourceImportTask = Task { [weak self] in
            let reading = await Task.detached(priority: .userInitiated) { ClipboardLinkOffer.readReply(text, surface: surface) }.value
            guard let self else { return }
            switch reading {
            case .list(let list):
                await self.runPastedLinkList(list, readID: readID, showsOwnArrival: showsOwnArrival)
            case .refused(let message):
                self.sourceImportTask = nil
                self.linkListArrival.finishRead(readID, .refused(message))
            case .link(let url):
                self.sourceImportTask = nil
                // The card shows the link import's own progress ("Adding the link…") from here; a refusal shows its
                // reason, and a friend's link opening its review is done, as an added list is. The add runs on the main
                // actor; the label lets the hang probe name it, as Paste & go's own does.
                let outcome = self.hangTelemetry.labels.scoped("pasteAndGo") {
                    self.pasteAndGoWithoutLinkList(url.absoluteString)
                }
                switch outcome {
                case .notAdded(let reason): self.linkListArrival.finishRead(readID, .refused(reason))
                case .openingShareLink, .addedText: self.linkListArrival.finishRead(readID, .added)
                case .resolvingLink, .readingLinkList: self.linkListArrival.finishRead(readID, .idle)
                }
            }
        }
    }

    /// Choose a File… on Your AI (Design 2a): reads the chosen `.json` off the main actor and runs a list through the
    /// arrival as a paste does. Every refusal has a message and imports nothing.
    func importAIReplyFile(_ url: URL) -> PasteAndGoOutcome {
        guard !linkListArrivalIsBusy else { return .notAdded(Self.collectionImportBusyMessage) }
        let readID = linkListArrival.beginRead(.yourAI)
        sourceImportTask = Task { [weak self] in
            let reading = await Task.detached(priority: .userInitiated) { () -> YourAIWords.FileReading in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                // Too large to read is refused before the bytes are loaded.
                if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > LinkListFile.maxFileBytes {
                    return .refused(LinkListFile.tooLargeMessage)
                }
                return YourAIWords.readFile(try? Data(contentsOf: url))
            }.value
            guard let self else { return }
            switch reading {
            case .list(let list):
                await self.runPastedLinkList(list, readID: readID)
            case .aiRules(let content):
                // A saved reply with the rules block (#4050): its rules wait on the Rules screen.
                self.sourceImportTask = nil
                let saved = await self.receiveAIRules(content, opensRules: true)
                self.linkListArrival.finishRead(readID, saved ? Self.aiRulesArrived(on: .yourAI) : .refused(AIRulesWords.couldNotKeep))
            case .refused(let message):
                self.sourceImportTask = nil
                self.linkListArrival.finishRead(readID, .refused(message))
            }
        }
        return .readingLinkList
    }

    /// Text that holds the link list marker but no list goes through Paste & go as plain text or a link, as before.
    private func finishPastedTextThatIsNotAList(_ text: String, html: String?, startSession: Bool, readID: Int) {
        switch pasteAndGoWithoutLinkList(text, html: html, startSession: startSession) {
        case .notAdded(let message):
            linkListArrival.finishRead(readID, .refused(message))
        case .addedText, .openingShareLink:
            linkListArrival.finishRead(readID, .added)
        case .resolvingLink, .readingLinkList:
            // The link import shows its own progress under the bar and closes the sheet when it is done.
            linkListArrival.finishRead(readID, .idle)
        }
    }
}

extension LinkListArrivalPlan.Route {
    /// Onboarding steps an arrival marks. A list always counts as the listener's own source; only the Quick Folder
    /// counts as adding from Files.
    var onboardingSteps: Set<OnboardingStep> {
        switch self {
        case .quickFolderAutomatic, .quickFolderTapped: return [.addedOwnSource, .addedFromFiles]
        case .pasteAndGo, .handoffFolder: return [.addedOwnSource]
        }
    }
}
