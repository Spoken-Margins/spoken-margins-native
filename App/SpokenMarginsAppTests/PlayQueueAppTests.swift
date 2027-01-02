import SessionKitPersistence
import XCTest
@testable import SessionKit
@testable import SpokenMarginsApp

/// #1990: "Play Next" and "Add to Queue" feed a queue, and the next queued item starts when the playing one finishes.
@MainActor
final class PlayQueueAppTests: XCTestCase {
    private func makeModel() -> Gate1AppModel {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.declineCurrentTerms()
        PlayQueueController.update(model) { $0.clear() }
        PlayQueueController.advanceInFlight = nil
        PlayQueueController.carriedSleepTimerItemId = nil
        PlayQueueController.pendingStart = PlayQueuePendingStart()
        return model
    }

    func testPlayNextGoesAheadOfWhatWasAlreadyQueued() {
        let model = makeModel()
        model.queueAppend(itemId: "item-pill")
        model.queuePlayNext(itemId: Gate1AppModel.welcomeSampleItemId)
        XCTAssertEqual(PlayQueueController.current(model).itemIds, [Gate1AppModel.welcomeSampleItemId, "item-pill"])
    }

    func testFinishingTheItemPlayingStartsTheNextQueuedItem() async throws {
        let model = makeModel()
        model.addSampleItem()
        model.startItem(id: "item-pill")
        let sessionId = try XCTUnwrap(model.snapshot.sessionId)
        model.queueAppend(itemId: Gate1AppModel.welcomeSampleItemId)

        var before = model.snapshot
        before.phase = .itemPlayback
        var after = before
        after.phase = .finished
        XCTAssertEqual(after.sessionId, sessionId)
        model.playQueueSnapshotChanged(from: before, to: after)
        await Task.yield()

        XCTAssertEqual(model.snapshot.itemId, Gate1AppModel.welcomeSampleItemId)
        XCTAssertTrue(PlayQueueController.current(model).isEmpty, "the started item leaves the queue")
    }

    /// Verification of #1990 (Done when 3): three queued items play one after another through the real model. Each hop is
    /// the finish edge of the session that is actually playing, so a hop that started the wrong item, started two, or did
    /// not leave the queue would show here. A queued item deleted from the Library in between is skipped.
    func testThreeQueuedItemsPlayInOrderAndADeletedOneIsSkipped() async throws {
        let model = makeModel()
        model.addSampleItem()
        let store = try model.requireStore()
        for id in ["queue-third", "queue-gone"] {
            try store.saveItem(Item(id: id, title: id, mediaType: "text", text: "One.\n\nTwo.", externalReference: nil, status: "Ready"))
        }
        try model.refreshLibraryRows(store: store)
        let first = "item-pill", second = Gate1AppModel.welcomeSampleItemId, third = "queue-third"
        model.startItem(id: first)
        model.queueAppend(itemId: second)
        model.queueAppend(itemId: "queue-gone")
        model.queueAppend(itemId: third)
        try store.deleteItem(id: "queue-gone")
        try model.refreshLibraryRows(store: store)

        var played = [try XCTUnwrap(model.snapshot.itemId)]
        for _ in 0..<2 {
            var before = model.snapshot
            before.phase = .itemPlayback
            var after = before
            after.phase = .finished
            model.playQueueSnapshotChanged(from: before, to: after)
            await Task.yield()
            await Task.yield()
            played.append(try XCTUnwrap(model.snapshot.itemId))
        }
        XCTAssertEqual(played, [first, second, third])
        XCTAssertTrue(PlayQueueController.current(model).isEmpty, "every started item left the queue")

        // The queue is now empty: the third item finishing starts nothing.
        var before = model.snapshot
        before.phase = .itemPlayback
        var after = before
        after.phase = .finished
        model.playQueueSnapshotChanged(from: before, to: after)
        await Task.yield()
        XCTAssertEqual(model.snapshot.itemId, third)
    }

    /// #4227: permanent delete took the item's rows and files but left its id in the queue's file until the next reorder or
    /// advance, so the same item imported again (a packet's id is deterministic) came back into the queue. Single and
    /// bulk delete both take the id out of the queue and its file; an item that is not deleted keeps its place.
    func testPermanentDeleteTakesTheItemOutOfTheQueueAndItsFile() throws {
        let model = makeModel()
        model.queueAppend(itemId: "item-pill")
        model.queueAppend(itemId: Gate1AppModel.welcomeSampleItemId)
        model.moveItemToTrash(id: "item-pill")
        XCTAssertEqual(PlayQueueController.current(model).itemIds, ["item-pill", Gate1AppModel.welcomeSampleItemId])

        model.permanentlyDeleteItem(id: "item-pill")

        XCTAssertEqual(PlayQueueController.current(model).itemIds, [Gate1AppModel.welcomeSampleItemId])
        let file = try model.applicationSupportDirectory().appending(path: "play-queue.json")
        XCTAssertEqual(PlayQueueStore(fileURL: file).load().itemIds, [Gate1AppModel.welcomeSampleItemId])
    }

    func testEmptyRecentlyDeletedTakesEveryDeletedItemOutOfTheQueue() {
        let model = makeModel()
        model.queueAppend(itemId: "item-pill")
        model.queueAppend(itemId: Gate1AppModel.welcomeSampleItemId)
        model.moveItemToTrash(id: "item-pill")

        model.permanentlyDeleteRecentlyDeletedItems()

        XCTAssertEqual(PlayQueueController.current(model).itemIds, [Gate1AppModel.welcomeSampleItemId])
    }

    /// The playing item reaches its end: the finish edge `playQueueSnapshotChanged` sees.
    private func finish(_ model: Gate1AppModel) {
        var before = model.snapshot
        before.phase = .itemPlayback
        var after = before
        after.phase = .finished
        model.playQueueSnapshotChanged(from: before, to: after)
    }

    /// End of Item (#5736, rewritten from #1990's "a sleep timer stops the whole run", whose rule this changes): A
    /// finishes, nothing else starts, B and C stay queued in order, the timer clears, and Next is offered for B.
    func testAFinishWithEndOfItemStartsNothingKeepsTheQueueAndOffersNext() async throws {
        let model = makeModel()
        model.addSampleItem()
        let second = Gate1AppModel.welcomeSampleItemId
        let third = try addThirdItem(model)
        model.startItem(id: "item-pill")
        model.queueAppend(itemId: second)
        model.queueAppend(itemId: third)
        XCTAssertTrue(model.canUseEndOfItemSleepTimer, "offered for an item with no chapters")
        model.armSleepTimer(.endOfItem)
        defer { model.cancelSleepTimer() }
        XCTAssertEqual(model.sleepTimerState, .armed(mode: .endOfItem, deadline: nil, chapterId: nil))

        // The real finish edge, through the snapshot itself, as playback writes it. (Calling `finish(model)` and then
        // setting a finished snapshot made a second edge after the timer had cleared, and that one advanced.)
        var playing = model.snapshot
        playing.phase = .itemPlayback
        model.snapshot = playing
        var finished = playing
        finished.phase = .finished
        model.snapshot = finished
        await Task.yield()

        XCTAssertEqual(model.snapshot.itemId, "item-pill")
        XCTAssertEqual(PlayQueueController.current(model).itemIds, [second, third])
        XCTAssertFalse(model.sleepTimerIsActive, "the timer clears at the end it was set for")
        XCTAssertEqual(model.chapterRowQueuedNextId, second, "Next is offered on the finished item")
    }

    /// End of Item with nothing queued, the single-item case: it stops and clears as well.
    func testEndOfItemOnASingleItemClearsAtItsEnd() async throws {
        let model = makeModel()
        model.startItem(id: "item-pill")
        model.armSleepTimer(.endOfItem)
        defer { model.cancelSleepTimer() }
        finish(model)
        await Task.yield()
        XCTAssertEqual(model.snapshot.itemId, "item-pill")
        XCTAssertFalse(model.sleepTimerIsActive)
    }

    /// A minutes timer with time left lets the queue move on and keeps its original deadline in B (#5736).
    func testAMinutesTimerCarriesItsDeadlineAcrossTheAdvance() async throws {
        let model = makeModel()
        model.addSampleItem()
        model.startItem(id: "item-pill")
        model.queueAppend(itemId: Gate1AppModel.welcomeSampleItemId)
        model.armSleepTimer(.minutes15)
        defer { model.cancelSleepTimer() }
        guard case .armed(_, let deadline?, _) = model.sleepTimerState else { return XCTFail("no deadline") }

        finish(model)
        try await pollUntilAdvanced(model, to: Gate1AppModel.welcomeSampleItemId)

        XCTAssertEqual(model.sleepTimerState, .armed(mode: .minutes15, deadline: deadline, chapterId: nil), "same deadline, not reset")
        XCTAssertTrue(PlayQueueController.current(model).isEmpty)
        XCTAssertNil(PlayQueueController.advanceInFlight, "the advance has finished")

        // And it still pauses in B when its time is up.
        model.reconcileSleepTimer(now: deadline.addingTimeInterval(1))
        XCTAssertFalse(model.sleepTimerIsActive)
    }

    /// A minutes timer whose time is up exactly at the item's end starts nothing (#5736).
    func testExpiryAtTheItemBoundaryStartsNothing() async throws {
        let model = makeModel()
        model.addSampleItem()
        model.startItem(id: "item-pill")
        model.queueAppend(itemId: Gate1AppModel.welcomeSampleItemId)
        model.sleepTimerState = .armed(mode: .minutes15, deadline: Date().addingTimeInterval(-1), chapterId: nil)
        defer { model.cancelSleepTimer() }

        finish(model)
        await Task.yield()

        XCTAssertEqual(model.snapshot.itemId, "item-pill")
        XCTAssertEqual(PlayQueueController.current(model).itemIds, [Gate1AppModel.welcomeSampleItemId])
        XCTAssertFalse(model.sleepTimerIsActive, "nothing is left to expire later onto a silent player")
    }

    /// Turn Off restores the queue's normal advance (#5736).
    func testTurningTheTimerOffRestoresTheAdvance() async throws {
        let model = makeModel()
        model.addSampleItem()
        model.startItem(id: "item-pill")
        model.queueAppend(itemId: Gate1AppModel.welcomeSampleItemId)
        model.armSleepTimer(.endOfItem)
        model.cancelSleepTimer()

        finish(model)
        try await pollUntilAdvanced(model, to: Gate1AppModel.welcomeSampleItemId)
        XCTAssertTrue(PlayQueueController.current(model).isEmpty)
    }

    /// The carry is for the item the advance started only: a start of any other item still clears the timer (#5736).
    func testACarriedTimerDoesNotSurviveAStartOfAnotherItem() async throws {
        let model = makeModel()
        model.addSampleItem()
        model.startItem(id: "item-pill")
        model.queueAppend(itemId: Gate1AppModel.welcomeSampleItemId)
        model.armSleepTimer(.minutes30)
        defer { model.cancelSleepTimer() }
        finish(model)
        try await pollUntilAdvanced(model, to: Gate1AppModel.welcomeSampleItemId)
        XCTAssertTrue(model.sleepTimerIsActive)

        model.startItem(id: "item-pill")
        XCTAssertFalse(model.sleepTimerIsActive, "a manual start of a different item clears it")
        XCTAssertNil(PlayQueueController.carriedSleepTimerItemId)
    }

    /// The carry is consumed by the advance's own start: a later start of that same item clears the timer, as any manual
    /// start does (#5736 Design, Behaviours 4 and 9; audit on 04b621a found the timer surviving a replay of B).
    func testACarriedTimerDoesNotSurviveALaterStartOfTheSameItem() async throws {
        let model = makeModel()
        model.addSampleItem()
        model.startItem(id: "item-pill")
        model.queueAppend(itemId: Gate1AppModel.welcomeSampleItemId)
        model.armSleepTimer(.minutes30)
        defer { model.cancelSleepTimer() }
        finish(model)
        try await pollUntilAdvanced(model, to: Gate1AppModel.welcomeSampleItemId)
        XCTAssertTrue(model.sleepTimerIsActive, "the timer carried into B")
        XCTAssertNil(PlayQueueController.carriedSleepTimerItemId, "B's start consumed the carry")

        // B, the last item queued, finishes with time left on the timer: nothing is queued, so the timer keeps running.
        finish(model)
        await Task.yield()
        XCTAssertTrue(model.sleepTimerIsActive)

        model.startItem(id: Gate1AppModel.welcomeSampleItemId)
        XCTAssertFalse(model.sleepTimerIsActive, "a manual start of B again clears it")
    }

    /// The carry belongs to the advance's own start: when that start is refused (here a streamed-only episode with no
    /// signal), a later manual start of the same item clears the timer like any other (#5736 Behaviour 9; audit on
    /// 125b513 found the carry left pointing at B, so B started by hand kept the timer).
    func testARefusedQueuedStartDropsTheCarrySoAManualStartClearsTheTimer() async throws {
        let model = makeModel()
        let store = try model.requireStore()
        let episode = Item(
            id: "queue-streamed-only", title: "Streamed Only Episode",
            mediaType: TargetType.transcriptBackedMedia.rawValue, text: nil,
            externalReference: "https://example.com/streamed-only", status: "ready", externalReferenceType: "url",
            media: ItemMedia(sourceType: .remoteStream, url: "https://cdn.example.com/streamed-only.mp3", durationMs: 900_000)
        )
        try store.saveItem(episode)
        try model.refreshLibraryRows(store: store)
        model.startItem(id: "item-pill")
        model.queueAppend(itemId: episode.id)
        model.armSleepTimer(.minutes30)
        defer { model.cancelSleepTimer(); model.connectivity.update(transport: .wifi, isOffline: false) }
        model.connectivity.update(transport: .unavailable, isOffline: true)

        finish(model)
        let deadline = Date().addingTimeInterval(10)
        while PlayQueueController.advanceInFlight != nil {
            guard Date() < deadline else { return XCTFail("the refused advance stayed in flight") }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.snapshot.itemId, "item-pill", "the offline start was refused")
        XCTAssertEqual(PlayQueueController.current(model).itemIds, [episode.id], "a refused start keeps its place in the queue")
        XCTAssertNil(PlayQueueController.pendingStart.itemId)
        XCTAssertNil(PlayQueueController.carriedSleepTimerItemId, "a refused start leaves no carry behind")
        XCTAssertTrue(model.sleepTimerIsActive, "the timer still has time left")

        model.connectivity.update(transport: .wifi, isOffline: false)
        model.startNewSession(id: episode.id)
        XCTAssertFalse(model.sleepTimerIsActive, "a manual start of the refused item clears the timer")
    }

    /// Review of #6390: a streamed-only episode that can't start offline keeps its place at the head of the queue, and
    /// the advance goes on to the next item that can start, instead of the episode blocking the queue at every finish.
    func testAnEpisodeThatCantStartOfflineKeepsItsPlaceAndTheNextItemPlays() async throws {
        let model = makeModel()
        model.addSampleItem()
        let store = try model.requireStore()
        let episode = Item(
            id: "queue-streamed-only-skip", title: "Streamed Only Episode",
            mediaType: TargetType.transcriptBackedMedia.rawValue, text: nil,
            externalReference: "https://example.com/streamed-only-skip", status: "ready", externalReferenceType: "url",
            media: ItemMedia(sourceType: .remoteStream, url: "https://cdn.example.com/streamed-only-skip.mp3", durationMs: 900_000)
        )
        try store.saveItem(episode)
        try model.refreshLibraryRows(store: store)
        model.startItem(id: "item-pill")
        model.queueAppend(itemId: episode.id)
        model.queueAppend(itemId: Gate1AppModel.welcomeSampleItemId)
        defer { model.connectivity.update(transport: .wifi, isOffline: false) }
        model.connectivity.update(transport: .unavailable, isOffline: true)

        finish(model)
        try await pollUntilAdvanced(model, to: Gate1AppModel.welcomeSampleItemId)
        XCTAssertEqual(PlayQueueController.current(model).itemIds, [episode.id], "the episode keeps its place; the started item left")
        XCTAssertNil(PlayQueueController.pendingStart.itemId)
    }

    private func pollUntilAdvanced(_ model: Gate1AppModel, to itemId: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(10)
        while model.snapshot.itemId != itemId || PlayQueueController.advanceInFlight != nil {
            guard Date() < deadline else { return XCTFail("the queue did not advance to \(itemId)", file: file, line: line) }
            await Task.yield()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testNothingStartsWhenTheQueueIsEmpty() async throws {
        let model = makeModel()
        model.startItem(id: "item-pill")
        var before = model.snapshot
        before.phase = .itemPlayback
        var after = before
        after.phase = .finished
        model.playQueueSnapshotChanged(from: before, to: after)
        await Task.yield()
        XCTAssertEqual(model.snapshot.itemId, "item-pill")
    }

    // The queue screen's edits (#1990).

    func testReorderingTheScreenRowsMovesTheRightItemEvenWithADeletedOneQueued() {
        let model = makeModel()
        model.addSampleItem()
        let welcome = Gate1AppModel.welcomeSampleItemId
        PlayQueueController.update(model) { queue in
            queue.append("deleted-item")
            queue.append(welcome)
            queue.append("item-pill")
        }
        // The screen shows [welcome, item-pill]; dragging row 1 to the top.
        model.moveInQueue(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        XCTAssertEqual(PlayQueueController.current(model).itemIds, ["item-pill", welcome])
        XCTAssertEqual(PlayQueueState.shared.itemIds, ["item-pill", welcome], "the screen follows the queue")
    }

    func testRemovingAndClearingTheQueueFromTheScreen() {
        let model = makeModel()
        model.queueAppend(itemId: "item-pill")
        model.queueAppend(itemId: Gate1AppModel.welcomeSampleItemId)
        model.removeFromQueue(itemId: "item-pill")
        XCTAssertEqual(PlayQueueController.current(model).itemIds, [Gate1AppModel.welcomeSampleItemId])
        model.clearPlayQueue()
        XCTAssertTrue(PlayQueueController.current(model).isEmpty)
        XCTAssertTrue(PlayQueueState.shared.itemIds.isEmpty)
    }

    func testPlayingAQueuedRowNowStartsItAndTakesItOutOfTheQueue() {
        let model = makeModel()
        model.addSampleItem()
        model.queueAppend(itemId: "item-pill")
        model.queueAppend(itemId: Gate1AppModel.welcomeSampleItemId)
        model.playQueuedItemNow(itemId: Gate1AppModel.welcomeSampleItemId)
        XCTAssertEqual(model.snapshot.itemId, Gate1AppModel.welcomeSampleItemId)
        XCTAssertEqual(PlayQueueController.current(model).itemIds, ["item-pill"])
    }
    // Next in queue on the playback screen's chapter row (#3914).

    /// A third real Library item, so the queue head after B is an item that can start (the race below needs that).
    private func addThirdItem(_ model: Gate1AppModel) throws -> String {
        let store = try model.requireStore()
        try store.saveItem(Item(id: "item-third", title: "Third", mediaType: "text", text: "One.\n\nTwo.", externalReference: nil, status: "Ready"))
        try model.refreshLibraryRows(store: store)
        return "item-third"
    }

    /// A is playing with B then C queued. The tap starts B once, B leaves the queue, and A keeps its place: it is neither
    /// finished nor put back on the queue.
    func testNextInQueueStartsTheQueuedItemOnceAndLeavesTheOneLeftUnfinished() throws {
        let model = makeModel()
        model.addSampleItem()
        let third = try addThirdItem(model)
        let second = Gate1AppModel.welcomeSampleItemId
        model.startItem(id: "item-pill")
        model.queueAppend(itemId: second)
        model.queueAppend(itemId: third)
        XCTAssertEqual(model.chapterRowQueuedNextId, second)

        model.playNextQueuedItem(expectedId: second)

        XCTAssertEqual(model.snapshot.itemId, second)
        XCTAssertEqual(PlayQueueController.current(model).itemIds, [third])
        XCTAssertFalse(PlayQueueController.current(model).contains("item-pill"), "the skipped item is not queued again")
        let left = try model.requireStore().loadSessions(itemId: "item-pill")
        XCTAssertFalse(left.isEmpty)
        XCTAssertTrue(left.allSatisfy { $0.phase != .finished && $0.completedAt == nil }, "the skipped item is not marked finished")
    }

    /// #5835: skipped from near its end, the item left behind is complete, and the banner says so with Undo. (The skip
    /// from the start is the test above, which keeps it unfinished.)
    func testNextInQueueNearTheEndMarksTheOneLeftComplete() throws {
        let model = makeModel()
        model.addSampleItem()
        let second = Gate1AppModel.welcomeSampleItemId
        model.startItem(id: "item-pill")
        model.queueAppend(itemId: second)
        let length = model.selectedItem.timelineSource.characterCount > 0
            ? model.selectedItem.timelineSource.characterCount : model.selectedItem.text.count
        var nearEnd = model.snapshot
        nearEnd.currentTextStart = length - 1
        model.snapshot = nearEnd

        model.playNextQueuedItem(expectedId: second)

        XCTAssertEqual(model.snapshot.itemId, second)
        XCTAssertNotNil(try model.requireStore().loadItem(id: "item-pill").sourceCompletedAt)
        XCTAssertNil(try model.requireStore().loadItem(id: second).sourceCompletedAt)
        XCTAssertEqual(model.feedbackEvent?.action?.identifier, "completion.undo.button")
    }

    /// Two taps drawn for the same item start it once and pop the queue once: after the first, the head is the next one.
    func testASecondTapOnNextInQueueDoesNothing() throws {
        let model = makeModel()
        model.addSampleItem()
        let third = try addThirdItem(model)
        let second = Gate1AppModel.welcomeSampleItemId
        model.startItem(id: "item-pill")
        model.queueAppend(itemId: second)
        model.queueAppend(itemId: third)
        model.playNextQueuedItem(expectedId: second)
        let session = model.snapshot.sessionId
        model.playNextQueuedItem(expectedId: second)
        XCTAssertEqual(model.snapshot.itemId, second)
        XCTAssertEqual(model.snapshot.sessionId, session, "no second session was started")
        XCTAssertEqual(PlayQueueController.current(model).itemIds, [third], "the queue was popped once")
    }

    /// A tap in the moment the queue advances by itself. The advance has already taken B off the queue and starts it a
    /// moment later; C is the new head and a real item. The button must not be offered for C then, and a tap drawn for
    /// C starts nothing: B starts once and C is still queued.
    func testATapAtTheQueuesOwnAdvanceStartsTheNextItemOnceAndLosesNothing() async throws {
        let model = makeModel()
        model.addSampleItem()
        let second = Gate1AppModel.welcomeSampleItemId
        let third = try addThirdItem(model)
        model.startItem(id: "item-pill")
        model.queueAppend(itemId: second)
        model.queueAppend(itemId: third)
        XCTAssertEqual(model.chapterRowQueuedNextId, second)

        var playing = model.snapshot
        playing.phase = .itemPlayback
        model.snapshot = playing
        var finished = playing
        finished.phase = .finished
        model.snapshot = finished // the edge: the advance chooses B now and starts it after this change has settled
        XCTAssertEqual(PlayQueueController.current(model).itemIds, [second, third], "B stays queued until its start")
        XCTAssertNil(model.chapterRowQueuedNextId, "the row does not offer C while the advance is pending")
        model.playNextQueuedItem(expectedId: third)
        await Task.yield()

        XCTAssertEqual(model.snapshot.itemId, second)
        XCTAssertEqual(PlayQueueController.current(model).itemIds, [third], "C was not started and not lost")
        XCTAssertEqual(try model.requireStore().loadSessions(itemId: third).count, 0)
    }

    /// The tap is an explicit start, so it cancels a running sleep timer as starting a queued item from the queue screen does.
    func testNextInQueueCancelsARunningSleepTimer() {
        let model = makeModel()
        model.addSampleItem()
        model.startItem(id: "item-pill")
        model.queueAppend(itemId: Gate1AppModel.welcomeSampleItemId)
        model.armSleepTimer(.minutes15)
        defer { model.cancelSleepTimer() }
        model.playNextQueuedItem(expectedId: Gate1AppModel.welcomeSampleItemId)
        XCTAssertFalse(model.sleepTimerIsActive)
        XCTAssertEqual(model.snapshot.itemId, Gate1AppModel.welcomeSampleItemId)
    }

    /// With nothing queued, or only the playing item at the head, there is nothing to offer and a stale tap does nothing.
    func testNextInQueueIsNotOfferedWithAnEmptyQueueOrOnlyThePlayingItem() {
        let model = makeModel()
        model.startItem(id: "item-pill")
        XCTAssertNil(model.chapterRowQueuedNextId)
        model.queueAppend(itemId: "item-pill")
        XCTAssertNil(model.chapterRowQueuedNextId, "the head is the item already playing")
    }
}
