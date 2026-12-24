import XCTest
import SessionKit
import SessionKitPersistence
@testable import SpokenMarginsApp

/// #4683, PR 3a: a link list from the listener's own AI arrives as a collection (or loose items), its follow entries wait
/// as suggestions, Undo takes back what the arrival made, and a pasted prompt is never added. Real temporary files and a
/// real store; links resolve through a per-address resolver, so no network is touched. The SessionKit rules (key,
/// banner, Undo selection, retry) are `LinkListArrivalPlanTests`; this checks the app runs them.
@MainActor
final class LinkListArrivalAppTests: XCTestCase {
    private var directories: [URL] = []
    /// The handoff folder the model under test drains (the model's source link store sits in the same temporary folder).
    private var handoffFolder: LinkListHandoffFolder!

    override func tearDown() {
        for directory in directories { try? FileManager.default.removeItem(at: directory) }
        directories.removeAll()
        // The suggestions and the last-arrival record live in the standard defaults.
        UserDefaults.standard.removeObject(forKey: AIFollowSuggestions.defaultsKey)
        UserDefaults.standard.removeObject(forKey: LinkListArrivalRecord.defaultsKey)
        UserDefaults.standard.removeObject(forKey: LinkListRetryLedger.handoffKey)
        UserDefaults.standard.removeObject(forKey: AIReplyExpectation.defaultsKey)
        super.tearDown()
    }

    private func makeModel(playable: [String: String] = [:]) throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: "link-list-arrival-\(UUID().uuidString)")
        directories.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        UserDefaults.standard.removeObject(forKey: AIFollowSuggestions.defaultsKey)
        UserDefaults.standard.removeObject(forKey: LinkListRetryLedger.handoffKey)
        let model = Gate1AppModel(
            sourceLinkResolver: ArrivalResolver(playable: playable),
            sourceLinkHandoffStore: SourceLinkHandoffStore(baseDirectory: root),
            audioPlaybackClient: NoopAudioPlaybackClient(),
            databaseURLOverride: root.appending(path: "library.sqlite"))
        handoffFolder = LinkListHandoffFolder(baseDirectory: root)
        model.resetAndSeed(); model.declineCurrentTerms()
        model.aiFollowSuggestionsModel.reload()
        return model
    }

    private let playable = [
        "https://example.com/one": "https://audio.example/one.mp3",
        "https://example.com/two": "https://audio.example/two.mp3",
    ]

    private func brief(title: String? = "Morning brief") -> LinkListFile {
        LinkListFile(title: title, entries: [
            .init(url: "https://example.com/one", title: "One"),
            .init(url: "https://feeds.example.org/show.xml", follow: true),
            .init(url: "https://example.com/two", title: "Two"),
        ])
    }

    func testATitledListArrivesAsACollectionWithUndoAndItsFollowsWaitAsSuggestions() async throws {
        let model = try makeModel(playable: playable)
        let screen = model.screen

        let result = await model.runLinkListArrival(brief(), route: .pasteAndGo)

        XCTAssertTrue(result.attempted)
        XCTAssertTrue(result.allLanded)
        XCTAssertEqual(model.feedbackEvent?.message, "Made “Morning brief” with 2 items. 1 show to review in Following.")
        XCTAssertEqual(model.feedbackEvent?.action?.identifier, "linkList.undo.button")
        let collection = try XCTUnwrap(model.libraryCollections.collections.first { $0.name == "Morning brief" })
        XCTAssertEqual(collection.itemIDs.count, 2, "the follow entry is not a member")
        XCTAssertEqual(model.aiFollowSuggestionsModel.suggestions.map(\.url), ["https://feeds.example.org/show.xml"])
        XCTAssertEqual(model.screen, screen, "an arrival opens nothing")
        XCTAssertNil(model.libraryCollections.importCapture)
        XCTAssertNil(model.sourceImportTask)
        XCTAssertEqual(LinkListArrivalRecord.load()?.title, "Morning brief")
    }

    func testTheSameListTwiceIsOneCollection() async throws {
        let model = try makeModel(playable: playable)
        await model.runLinkListArrival(brief(), route: .pasteAndGo)
        await model.runLinkListArrival(brief(), route: .quickFolderTapped)
        XCTAssertEqual(model.libraryCollections.collections.filter { $0.name.hasPrefix("Morning brief") }.count, 1)
        XCTAssertEqual(model.aiFollowSuggestionsModel.suggestions.count, 1, "the show is suggested once")
    }

    func testUndoMovesTheNewItemsAndTheCollectionAndTheSuggestionsAndIsUsedUpByTheFirstTap() async throws {
        let model = try makeModel(playable: playable)
        await model.runLinkListArrival(brief(), route: .pasteAndGo)
        let collection = try XCTUnwrap(model.libraryCollections.collections.first { $0.name == "Morning brief" })
        let made = collection.itemIDs
        let undo = try XCTUnwrap(model.feedbackEvent?.action)

        undo.perform()
        let firstBanner = try XCTUnwrap(model.trashUndo?.id)
        undo.perform() // a second tap does nothing: no second Recently Deleted banner
        XCTAssertEqual(model.trashUndo?.id, firstBanner)

        XCTAssertEqual(Set(model.trashUndo?.itemIds ?? []), Set(made), "only this arrival's items went to Recently Deleted")
        XCTAssertTrue(model.aiFollowSuggestionsModel.suggestions.isEmpty, "that list's suggestions went too")
        try await pollUntil { !model.libraryCollections.collections.contains { $0.id == collection.id } }
        XCTAssertFalse(model.libraryCollections.collections.contains { $0.id == collection.id })
    }

    func testAnUntitledListArrivesAsLooseItemsWithUndoAndNoCollection() async throws {
        let model = try makeModel(playable: playable)
        let collectionsBefore = model.libraryCollections.collections.count

        let result = await model.runLinkListArrival(brief(title: nil), route: .pasteAndGo)

        XCTAssertTrue(result.allLanded)
        XCTAssertEqual(model.feedbackEvent?.message, "Added 2 links from your list. 1 show to review in Following.")
        XCTAssertEqual(model.feedbackEvent?.action?.identifier, "linkList.undo.button")
        XCTAssertEqual(model.libraryCollections.collections.count, collectionsBefore)
        XCTAssertEqual(model.aiFollowSuggestionsModel.suggestions.count, 1)
    }

    func testAListOfOnlyShowsAddsNoItemsAndSaysSo() async throws {
        let model = try makeModel()
        let list = LinkListFile(title: "Shows", entries: [.init(url: "https://feeds.example.org/a.xml", follow: true)])
        let itemsBefore = model.libraryItems.count

        let result = await model.runLinkListArrival(list, route: .quickFolderAutomatic)

        XCTAssertTrue(result.allLanded)
        XCTAssertEqual(model.feedbackEvent?.message, "Your AI suggested 1 show. They're at the top of Following.")
        XCTAssertNil(model.feedbackEvent?.action, "nothing was made, so nothing to undo")
        XCTAssertEqual(model.libraryItems.count, itemsBefore)
        XCTAssertFalse(model.libraryCollections.collections.contains { $0.name == "Shows" })
    }

    func testABadLinkIsCountedAsNotLandedSoTheQuickFolderCanTryAgain() async throws {
        let model = try makeModel(playable: playable)
        let list = LinkListFile(title: "Mixed", entries: [
            .init(url: "https://example.com/one"), .init(url: "https://example.com/broken"),
        ])
        let result = await model.runLinkListArrival(list, route: .quickFolderAutomatic)
        XCTAssertTrue(result.attempted)
        XCTAssertFalse(result.allLanded)
        XCTAssertEqual(model.feedbackEvent?.kind, .warning)
    }

    func testAPastedReplyGoesThroughPasteAndGoToACollection() async throws {
        let model = try makeModel(playable: playable)
        let reply = """
        Here is your brief:

        ```json
        {"schemaVersion":"spoken-margins.link-list.v1","title":"Pasted brief","entries":[{"url":"https://example.com/one"},{"url":"https://example.com/two"}]}
        ```
        """

        XCTAssertEqual(model.pasteAndGo(reply), .readingLinkList)
        try await pollUntil { model.linkListArrival.phase == .added }

        XCTAssertEqual(model.linkListArrival.phase, .added)
        XCTAssertEqual(model.libraryCollections.collections.first { $0.name == "Pasted brief" }?.itemIDs.count, 2)
        XCTAssertNil(model.sourceImportTask)
    }

    func testThePromptTheAppGivesIsNeverPastedAsABrief() async throws {
        let model = try makeModel(playable: playable)
        let prompt = AssistantSetupPrompt.make(date: Date())
        let collectionsBefore = model.libraryCollections.collections.count
        let itemsBefore = model.libraryItems.count

        XCTAssertEqual(model.pasteAndGo(prompt), .notAdded(LinkListArrivalPlan.assistantPromptMessage))

        XCTAssertEqual(model.libraryCollections.collections.count, collectionsBefore)
        XCTAssertEqual(model.libraryItems.count, itemsBefore)
        XCTAssertNil(model.sourceImportTask)
    }

    func testAPastedLinkListWhileAnotherImportRunsShowsTheBusyLine() async throws {
        let model = try makeModel(playable: playable)
        model.libraryCollections.importCapture = CollectionImportCapture() // an import is mid-way
        let reply = #"{"schemaVersion":"spoken-margins.link-list.v1","entries":[{"url":"https://example.com/one"}]}"#

        XCTAssertEqual(model.pasteAndGo(reply), .notAdded(Gate1AppModel.collectionImportBusyMessage))
    }

    // MARK: Your AI round trip (#5472)

    /// Last list says how every attempted arrival went, a failure included (before #5472 only one that made something).
    func testAFailureOnlyArrivalIsRecordedWithItsBannerLine() async throws {
        let model = try makeModel(playable: playable)
        let list = LinkListFile(title: "Broken brief", entries: [.init(url: "https://example.com/broken")])

        let result = await model.runLinkListArrival(list, route: .quickFolderAutomatic)

        XCTAssertTrue(result.attempted)
        let record = try XCTUnwrap(LinkListArrivalRecord.load())
        XCTAssertEqual(record.title, "Broken brief")
        XCTAssertNotNil(LinkListArrivalRecord.resultLine(record), "the result line is there for a failure")
        if let message = result.message { XCTAssertEqual(record.summary, message, "word for word the banner's line") }
    }

    func testAnArrivalEndsTheReplyExpectation() async throws {
        let model = try makeModel(playable: playable)
        AIReplyExpectation.start(changeCount: 1)
        await model.runLinkListArrival(brief(), route: .pasteAndGo)
        XCTAssertNil(AIReplyExpectation.load())
    }

    func testYourAIsPasteRunsAReplyAndRefusesEverythingElse() async throws {
        let model = try makeModel(playable: playable)
        let reply = """
        ```json
        {"schemaVersion":"spoken-margins.link-list.v1","title":"Your AI brief","entries":[{"url":"https://example.com/one"}]}
        ```
        """
        XCTAssertEqual(model.pasteAIReply(reply, surface: .yourAI), .readingLinkList)
        try await pollUntil { model.linkListArrival.phase == .added }
        XCTAssertEqual(model.libraryCollections.collections.first { $0.name == "Your AI brief" }?.itemIDs.count, 1)

        let itemsBefore = model.libraryItems.count
        XCTAssertEqual(model.pasteAIReply("https://example.com/two", surface: .yourAI), .notAdded(YourAIWords.notAList))
        XCTAssertEqual(model.pasteAIReply("just words", surface: .yourAI), .notAdded(YourAIWords.notAList))
        XCTAssertEqual(model.pasteAIReply("", surface: .yourAI), .notAdded(YourAIWords.nothingCopied))
        XCTAssertEqual(model.pasteAIReply(AssistantSetupPrompt.make(date: Date()), surface: .yourAI),
                       .notAdded(LinkListArrivalPlan.assistantPromptMessage))
        XCTAssertEqual(model.libraryItems.count, itemsBefore, "nothing added from a refusal")
    }

    func testYourAIsPasteOfflineAndBusyGiveTheirMessagesAndNoArrival() async throws {
        let model = try makeModel(playable: playable)
        let reply = #"{"schemaVersion":"spoken-margins.link-list.v1","title":"Offline brief","entries":[{"url":"https://example.com/one"}]}"#
        model.connectivity.update(transport: .unavailable, isOffline: true)
        XCTAssertEqual(model.pasteAIReply(reply, surface: .yourAI), .readingLinkList)
        try await pollUntil { model.linkListArrival.phase == .refused(Gate1AppModel.linkListOfflinePasteMessage) }
        XCTAssertFalse(model.libraryCollections.collections.contains { $0.name == "Offline brief" })

        model.connectivity.update(transport: .wifi, isOffline: false)
        model.libraryCollections.importCapture = CollectionImportCapture()
        XCTAssertEqual(model.pasteAIReply(reply, surface: .card), .notAdded(Gate1AppModel.collectionImportBusyMessage))
    }

    /// Done when 1: a JSON reply without its format line is refused on Paste & go too, never added as text to read aloud.
    func testPasteAndGoRefusesAnUnmarkedListInsteadOfAddingItAsText() async throws {
        let model = try makeModel(playable: playable)
        let itemsBefore = model.libraryItems.count
        let unmarked = """
        ```json
        {"title":"Brief","entries":[{"url":"https://example.com/one"},{"url":"https://example.com/two"}]}
        ```
        """
        XCTAssertEqual(model.pasteAndGo(unmarked), .readingLinkList)
        try await pollUntil { model.linkListArrival.phase == .refused(YourAIWords.missingFormatLine) }
        XCTAssertEqual(model.libraryItems.count, itemsBefore)
        XCTAssertNil(model.sourceImportTask)
    }

    /// Audit on 4220f7d: the card's list moved Paste & go's bar when the Add sheet was opened over the card (an added list
    /// closed the sheet; a refusal showed under the bar). A read's outcome now reaches only the surface that started it,
    /// and two reads that end alike are still two changes.
    func testTheCardsListReadIsTheCardsAloneAndEachReadIsItsOwnChange() async throws {
        let model = try makeModel(playable: playable)
        let reply = #"{"schemaVersion":"spoken-margins.link-list.v1","title":"Card brief","entries":[{"url":"https://example.com/one"}]}"#
        let offline = LinkListArrivalState.Phase.refused(Gate1AppModel.linkListOfflinePasteMessage)
        model.connectivity.update(transport: .unavailable, isOffline: true)

        XCTAssertEqual(model.pasteAIReply(reply, surface: .card), .readingLinkList)
        let first = try XCTUnwrap(model.linkListArrival.read)
        XCTAssertEqual(first.surface, .card)
        try await pollUntil { model.linkListArrival.phase == offline }
        let finished = try XCTUnwrap(model.linkListArrival.read)
        XCTAssertEqual(finished.outcome(for: .card), offline)
        XCTAssertNil(finished.outcome(for: .pasteAndGo), "the Add sheet's bar never takes the card's list")
        XCTAssertNil(finished.outcome(for: .yourAI))

        XCTAssertEqual(model.pasteAIReply(reply, surface: .card), .readingLinkList)
        try await pollUntil { model.linkListArrival.phase == offline }
        XCTAssertNotEqual(model.linkListArrival.read, finished, "the same refusal again is a new read")
    }

    /// Opening the Add sheet settles the copy; the card stays while its own list is read, so its result has somewhere to show.
    func testTheCardStaysForItsListWhenTheAddSheetSettlesTheCopy() throws {
        let suite = "LinkListArrivalAppTests.card.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let clipboard = ClipboardLinkOfferModel(defaults: defaults)
        clipboard.beganReadingList()
        clipboard.markHandled() // the Add sheet opened
        XCTAssertTrue(clipboard.showsCard)
        clipboard.endedReadingList()
        XCTAssertFalse(clipboard.showsCard)
    }

    func testAnArrivalWhileAnotherImportRunsIsNotTriedAndDoesNotTakeItsCapture() async throws {
        let model = try makeModel(playable: playable)
        let running = CollectionImportCapture()
        model.libraryCollections.importCapture = running // a Files folder import began while the entry waited

        let result = await model.runLinkListArrival(brief(), route: .quickFolderAutomatic)

        XCTAssertFalse(result.attempted)
        XCTAssertEqual(result.notTried, .busy)
        XCTAssertTrue(model.libraryCollections.importCapture === running)
        XCTAssertFalse(model.libraryCollections.collections.contains { $0.name == "Morning brief" })
    }

    func testOfflineNothingIsTriedAndNothingIsCounted() async throws {
        let model = try makeModel(playable: playable)
        model.connectivity.update(transport: .unavailable, isOffline: true)
        let itemsBefore = model.libraryItems.count

        let result = await model.runLinkListArrival(brief(), route: .quickFolderAutomatic)

        XCTAssertFalse(result.attempted)
        XCTAssertEqual(result.notTried, .offline)
        XCTAssertEqual(model.libraryItems.count, itemsBefore)
        XCTAssertTrue(model.aiFollowSuggestionsModel.suggestions.isEmpty, "nothing is stored until the list is tried")
    }

    func testASharedLinkThatDrainsDuringAnArrivalKeepsItsOwnItemAndBanner() async throws {
        let model = try makeModel()
        let shared = try XCTUnwrap(model.libraryItems.first?.id) // stands for the page a Safari share just saved
        let running = CollectionImportCapture()
        model.libraryCollections.importCapture = running // a list is mid-arrival
        model.feedbackEvent = nil

        model.reportPendingHandoffsAdded(itemIds: [shared])

        XCTAssertNotNil(model.feedbackEvent, "the share's own banner is shown, not held by the arrival")
        XCTAssertTrue(running.take().itemIDs.isEmpty, "the share is not counted as one of the list's items")
        XCTAssertTrue(model.libraryCollections.importCapture === running, "the arrival keeps its capture")
    }

    // MARK: - The handoff folder (#4683 PR 3b)

    func testASavedHandoffListIsAddedOnTheNextDrainAndItsFileIsRemoved() async throws {
        let model = try makeModel(playable: playable)
        let entry = try handoffFolder.save(brief())
        let screen = model.screen

        await model.drainLinkListHandoffs()

        XCTAssertEqual(model.libraryCollections.collections.first { $0.name == "Morning brief" }?.itemIDs.count, 2)
        XCTAssertEqual(model.aiFollowSuggestionsModel.suggestions.map(\.url), ["https://feeds.example.org/show.xml"])
        XCTAssertEqual(model.feedbackEvent?.action?.identifier, "linkList.undo.button")
        XCTAssertFalse(handoffFolder.pending().contains { $0.id == entry.id }, "every link landed, so the file is gone")
        XCTAssertEqual(model.screen, screen, "a drain opens nothing")
        XCTAssertNil(model.sourceImportTask, "the drain's hold on the gate is released")
        XCTAssertFalse(model.linkListArrival.isDrainingHandoffs)
    }

    func testTheSameListFromTheHandoffFolderAndPasteAndGoIsOneCollection() async throws {
        let model = try makeModel(playable: playable)
        await model.runLinkListArrival(brief(), route: .pasteAndGo)
        try handoffFolder.save(brief())

        await model.drainLinkListHandoffs()

        XCTAssertEqual(model.libraryCollections.collections.filter { $0.name.hasPrefix("Morning brief") }.count, 1)
        XCTAssertTrue(handoffFolder.pending().isEmpty)
    }

    func testOfflineTheHandoffFileStaysAndNothingIsCounted() async throws {
        let model = try makeModel(playable: playable)
        let entry = try handoffFolder.save(brief())
        model.connectivity.update(transport: .unavailable, isOffline: true)
        let itemsBefore = model.libraryItems.count

        await model.drainLinkListHandoffs()

        XCTAssertEqual(handoffFolder.pending().map(\.id), [entry.id])
        XCTAssertEqual(model.linkListArrival.handoffRetry.tries(for: entry.id), 0)
        XCTAssertEqual(model.libraryItems.count, itemsBefore)
        XCTAssertNil(model.sourceImportTask)

        // Back online, the same file adds.
        model.connectivity.update(transport: .wifi, isOffline: false)
        await model.drainLinkListHandoffs()
        XCTAssertTrue(handoffFolder.pending().isEmpty)
        XCTAssertNotNil(model.libraryCollections.collections.first { $0.name == "Morning brief" })
    }

    func testAnUnreadableHandoffFileIsRemovedAtOnceWithABanner() async throws {
        let model = try makeModel(playable: playable)
        let entry = try handoffFolder.save(brief())
        try Data("{ cut short".utf8).write(to: entry.url)

        await model.drainLinkListHandoffs()

        XCTAssertTrue(handoffFolder.pending().isEmpty)
        XCTAssertEqual(model.feedbackEvent?.message, LinkListArrivalPlan.unreadableHandoffMessage)
        XCTAssertEqual(model.feedbackEvent?.kind, .error)
        XCTAssertFalse(model.libraryCollections.collections.contains { $0.name == "Morning brief" })
    }

    func testAHandoffFileWithABadLinkIsCountedAndRemovedOnItsThirdFailedForegroundOnline() async throws {
        let model = try makeModel(playable: playable)
        let mixed = LinkListFile(title: "Mixed", entries: [
            .init(url: "https://example.com/one"), .init(url: "https://example.com/broken"),
        ])
        let entry = try handoffFolder.save(mixed)

        await model.drainLinkListHandoffs()
        XCTAssertEqual(model.linkListArrival.handoffRetry.tries(for: entry.id), 1)
        XCTAssertEqual(handoffFolder.pending().map(\.id), [entry.id])
        model.linkListArrival.releaseHeldHandoffFiles() // the app comes forward
        await model.drainLinkListHandoffs()
        XCTAssertEqual(model.linkListArrival.handoffRetry.tries(for: entry.id), 2)
        XCTAssertEqual(handoffFolder.pending().map(\.id), [entry.id])
        model.linkListArrival.releaseHeldHandoffFiles()
        await model.drainLinkListHandoffs()

        XCTAssertTrue(handoffFolder.pending().isEmpty, "the third failed try removes it")
        XCTAssertEqual(model.linkListArrival.handoffRetry.tries(for: entry.id), 0)
        XCTAssertEqual(model.feedbackEvent?.kind, .warning, "the arrival's banner names what couldn't be added")
        XCTAssertEqual(model.feedbackEvent?.message, "“Mixed” has 1 item. 1 not added.", "the retry says what the list holds (#5071)")
    }

    /// A share, a Retry and the network's return all run the drain: within one foreground a list with a dead link is tried once.
    func testSeveralDrainsInOneForegroundSpendOnlyOneTry() async throws {
        let model = try makeModel(playable: playable)
        let entry = try handoffFolder.save(LinkListFile(title: "Mixed", entries: [
            .init(url: "https://example.com/one"), .init(url: "https://example.com/broken"),
        ]))

        for _ in 0..<4 { await model.drainLinkListHandoffs() }

        XCTAssertEqual(model.linkListArrival.handoffRetry.tries(for: entry.id), 1)
        XCTAssertEqual(handoffFolder.pending().map(\.id), [entry.id])
    }

    /// The audit's case: a list that partly failed is kept for a retry, and Undo must take the list back for good.
    func testUndoOnAPartlyFailedHandoffListRemovesItsFileSoTheNextForegroundDoesNotAddItBack() async throws {
        let model = try makeModel(playable: playable)
        let entry = try handoffFolder.save(LinkListFile(title: "Mixed", entries: [
            .init(url: "https://example.com/one"), .init(url: "https://example.com/broken"),
        ]))
        await model.drainLinkListHandoffs()
        XCTAssertEqual(handoffFolder.pending().map(\.id), [entry.id], "kept for a retry")
        let undo = try XCTUnwrap(model.feedbackEvent?.action)

        undo.perform()
        try await pollUntil { !model.libraryCollections.collections.contains { $0.name == "Mixed" } && self.handoffFolder.pending().isEmpty }

        XCTAssertEqual(model.linkListArrival.handoffRetry.tries(for: entry.id), 0)
        model.linkListArrival.releaseHeldHandoffFiles() // the app comes forward
        await model.drainLinkListHandoffs()
        XCTAssertFalse(model.libraryCollections.collections.contains { $0.name == "Mixed" }, "Undo is not reversed")
        XCTAssertTrue(handoffFolder.pending().isEmpty)
    }

    func testTwoHandoffFilesOnOneForegroundArriveOneAfterTheOther() async throws {
        let model = try makeModel(playable: playable)
        try handoffFolder.save(LinkListFile(title: "First brief", entries: [.init(url: "https://example.com/one")]))
        try handoffFolder.save(LinkListFile(title: "Second brief", entries: [.init(url: "https://example.com/two")]))

        await model.drainLinkListHandoffs()

        XCTAssertNotNil(model.libraryCollections.collections.first { $0.name == "First brief" })
        XCTAssertNotNil(model.libraryCollections.collections.first { $0.name == "Second brief" })
        XCTAssertTrue(handoffFolder.pending().isEmpty)
    }

    func testTheDrainStopsAtAClosedGateAndLeavesTheFilesForTheNextForeground() async throws {
        let model = try makeModel(playable: playable)
        let entry = try handoffFolder.save(brief())
        let running = CollectionImportCapture()
        model.libraryCollections.importCapture = running // a Files folder import is mid-way

        await model.drainLinkListHandoffs()

        XCTAssertEqual(handoffFolder.pending().map(\.id), [entry.id])
        XCTAssertEqual(model.linkListArrival.handoffRetry.tries(for: entry.id), 0)
        XCTAssertTrue(model.libraryCollections.importCapture === running, "the drain never takes over another import's capture")
        XCTAssertNil(model.sourceImportTask)
    }

    func testADrainWhileAnotherDrainRunsLeavesIt() async throws {
        let model = try makeModel(playable: playable)
        let entry = try handoffFolder.save(brief())
        model.linkListArrival.isDrainingHandoffs = true // a drain is at work

        await model.drainLinkListHandoffs()

        XCTAssertEqual(handoffFolder.pending().map(\.id), [entry.id])
        XCTAssertTrue(model.linkListArrival.isDrainingHandoffs, "it did not clear the other drain's flag")
    }

    // MARK: - #6373: a pasted reply's stops for an article already in the Library

    private let essayText = """
        If you collected lists of techniques for doing great work in a lot of different fields, what would the \
        intersection look like? The first step is to decide what to work on. The work you choose needs to have three \
        qualities: it has to be something you have a natural aptitude for, that you have a deep interest in, and that \
        offers scope to do great work. Curiosity is the key to all four steps in doing great work.
        """

    private func essayReply(_ quotes: [String]) throws -> LinkListFile {
        let stops = quotes.map { "{\"quote\": \"\($0)\", \"note\": \"A note\"}" }.joined(separator: ", ")
        let json = """
        {"schemaVersion": "spoken-margins.link-list.v1", "by": "Claude", "entries": [
          {"url": "https://example.com/greatwork", "title": "How to Do Great Work", "stops": [\(stops)]}
        ]}
        """
        guard case .linkList(let list) = LinkListFile.recognize(Data(json.utf8)) else { throw XCTSkip("not a link list") }
        return list
    }

    private func modelWithEssay() throws -> Gate1AppModel {
        let model = try makeModel()
        let store = try XCTUnwrap(model.store)
        try store.saveItem(Item(id: "item-greatwork", title: "How to Do Great Work", mediaType: "article", text: essayText,
                                externalReference: "https://example.com/greatwork", status: "ready"))
        try model.refreshLibraryRows(store: store)
        return model
    }

    /// The Test Desk saw "Nothing was added from that list." after three stops were stored on an article already in the
    /// Library (#6191's proof). The paste now closes as added and says what it holds; Add rewrites Last list to the stops.
    func testAPastedReplyForAnArticleInTheLibrarySaysItsStopsNotNothingAdded() async throws {
        let model = try modelWithEssay()
        let list = try essayReply([
            "If you collected lists of techniques for doing great work",
            "The first step is to decide what to work on",
            "Curiosity is the key to all four steps in doing great work",
        ])
        let readID = model.linkListArrival.beginRead(.yourAI)

        await model.runPastedLinkList(list, readID: readID, showsOwnArrival: true)

        XCTAssertEqual(model.linkListArrival.phase, .added, "the paste is not refused as nothing added")
        XCTAssertEqual(LinkListArrivalRecord.load()?.summary,
                       "3 stops from Claude for \u{201C}How to Do Great Work\u{201D}, ready to add.")
        try await pollUntil { model.goodParts.sheet != nil }
        XCTAssertEqual(model.goodParts.sheet?.fromListArrival, true)

        model.goodPartsAdd()
        try await pollUntil { model.goodParts.sheet == nil }
        XCTAssertEqual(LinkListArrivalRecord.load()?.summary, "3 stops added to \u{201C}How to Do Great Work\u{201D}.")
        let store = try XCTUnwrap(model.store)
        XCTAssertEqual(try store.loadImportedCommentaryLayers(itemId: "item-greatwork").filter(\.isStopLayer).count, 1)
    }

    /// A set that asks opens its Manage sheet with the answers already read (#6345, #6478): rows that grew after the sheet
    /// was drawn moved Ask again and Remove.
    func testManagingASetThatAsksOpensTheSheetWithItsAnswersRead() async throws {
        let model = try modelWithEssay()
        let json = """
        {"schemaVersion": "spoken-margins.link-list.v1", "by": "Claude", "entries": [
          {"url": "https://example.com/greatwork", "title": "How to Do Great Work", "stops": [
            {"quote": "The first step is to decide what to work on", "note": "Start now?",
             "decision": {"id": "start", "options": ["Now", "Later"], "default": "Now"}}]}
        ]}
        """
        guard case .linkList(let list) = LinkListFile.recognize(Data(json.utf8)) else { return XCTFail("not a link list") }
        let readID = model.linkListArrival.beginRead(.yourAI)
        await model.runPastedLinkList(list, readID: readID, showsOwnArrival: true)
        try await pollUntil { model.goodParts.sheet != nil }
        model.goodPartsAdd()
        try await pollUntil { model.goodParts.sheet == nil }
        model.openItem(id: "item-greatwork")
        try await pollUntil { model.selectedItem.importedCommentaryLayers.contains(where: \.isStopLayer) }

        model.openFindGoodParts()

        XCTAssertNil(model.goodParts.sheet, "the sheet waits for the answers")
        try await pollUntil { model.goodParts.sheet != nil }
        XCTAssertEqual(model.goodParts.answers?.rows.map(\.id), ["start"])
    }

    /// A reply whose passages are not in the article adds nothing: the paste says "Nothing was added from that list." and
    /// the Last list keeps the Preview's reason.
    func testAPastedReplyWithNoPassageFoundSaysNothingWasAdded() async throws {
        let model = try modelWithEssay()
        let list = try essayReply(["Words that are nowhere in this essay at all, none of them"])
        let readID = model.linkListArrival.beginRead(.yourAI)

        await model.runPastedLinkList(list, readID: readID)

        XCTAssertEqual(model.linkListArrival.phase, .refused(LinkListArrivalPlan.nothingAddedMessage))
        XCTAssertEqual(LinkListArrivalRecord.load()?.summary,
                       "None of the passages were found in \u{201C}How to Do Great Work\u{201D}.")
    }

    /// ✕, a swipe down or Not now on a pasted list's Preview: the Last list says the stops were not added, never "ready to add".
    func testClosingAPastedReplysPreviewWithoutAddSaysNotAdded() async throws {
        let model = try modelWithEssay()
        let list = try essayReply(["The first step is to decide what to work on"])
        let readID = model.linkListArrival.beginRead(.yourAI)
        await model.runPastedLinkList(list, readID: readID)
        try await pollUntil { model.goodParts.sheet != nil }

        model.goodParts.sheet = nil // what a swipe down does through the sheet's binding

        XCTAssertEqual(LinkListArrivalRecord.load()?.summary,
                       "Not added: 1 stop from Claude for \u{201C}How to Do Great Work\u{201D}.")
    }

    /// #6373 audit: a Preview held while Settings covers the root can be dropped before it shows (another sheet wins, or
    /// ten minutes pass). The Last list then says the stops were not added, not "ready to add" for a Preview never seen.
    func testAPastedReplysPreviewDroppedBeforeItShowsSaysNotAdded() async throws {
        let model = try modelWithEssay()
        let list = try essayReply(["The first step is to decide what to work on"])
        let readID = model.linkListArrival.beginRead(.yourAI)
        await model.runPastedLinkList(list, readID: readID)
        try await pollUntil { model.goodParts.sheet != nil }
        let held = try XCTUnwrap(model.goodParts.sheet)
        model.goodParts.storedArrivalSheetID = held.id // take it down without writing, to hold it again below
        model.goodParts.close()
        let ready = "1 stop from Claude for \u{201C}How to Do Great Work\u{201D}, ready to add."
        XCTAssertEqual(LinkListArrivalRecord.load()?.summary, ready)

        model.goodParts.present(held, whenClear: { true }) // Settings is still up around Your AI's Paste row
        XCTAssertEqual(model.goodParts.waitingSheetID, held.id)
        model.goodParts.sheet = GoodPartsModel.Sheet(
            itemId: "other", title: "Other", kindLine: "Article", sourceLine: "", source: .link("https://example.org/other"),
            strip: GoodPartsStripModel.make(chapters: [], textLength: 1_000), phase: .ask)
        try await pollUntil { model.goodParts.waitingSheetID == nil }

        XCTAssertEqual(LinkListArrivalRecord.resultLine(LinkListArrivalRecord.load()),
                       "Not added: 1 stop from Claude for \u{201C}How to Do Great Work\u{201D}.")
    }

    /// A list that truly changed nothing, and said why itself, still reads "Nothing was added from that list."
    func testAnArrivalThatChangedNothingStillSaysNothingWasAdded() {
        let nothing = Gate1AppModel.LinkListArrivalResult(
            attempted: true, notTried: nil, allLanded: false, changedAnything: false, message: nil, kind: nil)
        XCTAssertEqual(Gate1AppModel.pasteOutcome(nothing), .refused(LinkListArrivalPlan.nothingAddedMessage))
        let stops = Gate1AppModel.LinkListArrivalResult(
            attempted: true, notTried: nil, allLanded: true, changedAnything: true, message: "3 stops", kind: .success)
        XCTAssertEqual(Gate1AppModel.pasteOutcome(stops), .added)
    }
}

/// Playable for the addresses it knows; anything else fails the way an unreachable page does.
private struct ArrivalResolver: LinkResolutionClient {
    var playable: [String: String]

    func resolve(_ request: LinkResolutionRequest) throws -> LinkResolutionResult {
        guard let audioURL = playable[request.inputURL] else { throw URLError(.cannotFindHost) }
        return LinkResolutionResult(
            requestId: request.id, status: .playable,
            originalLink: SourceLink(url: request.inputURL, role: "discovery"),
            selectedCandidate: LinkResolutionCandidate(
                sourceLink: SourceLink(url: audioURL, role: "media"), title: audioURL, durationMs: 300_000,
                audioURL: audioURL, confidence: 1))
    }
}
