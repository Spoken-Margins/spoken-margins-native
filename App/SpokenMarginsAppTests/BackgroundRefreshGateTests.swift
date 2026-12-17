import XCTest
import SessionKit
import SessionKitAudio
@testable import SpokenMarginsApp

/// #2102: a reload read off the main thread may publish only while nothing newer has happened. The first version of
/// the Library and item refreshes had no such check in a test, so a slow read could overwrite a newer screen.
@MainActor
final class BackgroundRefreshGateTests: XCTestCase {
    private var priorTermsVersion: Any?
    private var priorTermsDate: Any?

    override func setUpWithError() throws {
        try super.setUpWithError()
        // The lane wipes the app's data, and this class runs first, so no earlier test had accepted the terms. The
        // first playback then waited for the terms decision and started no session.
        priorTermsVersion = UserDefaults.standard.object(forKey: SpokenMarginsTerms.acceptanceVersionKey)
        priorTermsDate = UserDefaults.standard.object(forKey: SpokenMarginsTerms.acceptanceDateKey)
        SpokenMarginsTerms.recordAcceptance()
    }

    override func tearDownWithError() throws {
        for (value, key) in [(priorTermsVersion, SpokenMarginsTerms.acceptanceVersionKey), (priorTermsDate, SpokenMarginsTerms.acceptanceDateKey)] {
            if let value {
                UserDefaults.standard.set(value, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        try super.tearDownWithError()
    }

    func testANewerReloadOvertakesTheOneInFlight() {
        let gate = BackgroundRefreshGate()
        let first = gate.beginItem()
        XCTAssertTrue(gate.isCurrentItem(first))
        let second = gate.beginItem()
        XCTAssertFalse(gate.isCurrentItem(first), "the older read must not publish after a newer one began")
        XCTAssertTrue(gate.isCurrentItem(second))
    }

    func testAnotherAssignmentToTheSelectedItemOvertakesTheReload() {
        let gate = BackgroundRefreshGate()
        let reload = gate.beginItem()
        gate.selectionWasAssigned()
        XCTAssertFalse(gate.isCurrentItem(reload), "opening another item while a read is in flight drops that read")
    }

    func testPublishingTheReloadItselfDoesNotInvalidateIt() {
        let gate = BackgroundRefreshGate()
        let reload = gate.beginItem()
        gate.publishItem {
            gate.selectionWasAssigned() // the didSet fires for our own assignment
        }
        XCTAssertTrue(gate.isCurrentItem(reload))
    }

    func testTheLibraryAndItemGenerationsAreIndependent() {
        let gate = BackgroundRefreshGate()
        let item = gate.beginItem()
        let library = gate.beginLibrary()
        _ = gate.beginLibrary()
        XCTAssertFalse(gate.isCurrentLibrary(library))
        XCTAssertTrue(gate.isCurrentItem(item), "a newer Library read leaves the item reload alone")
    }

    func testAnItemOpenedWhileAPauseReloadsIsNotOverwrittenByTheOlderRead() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let held = HeldReads()
        model.backgroundItemRead = { load in
            let call = held.next()
            let detail = try? load()
            held.started.continuation.yield(())
            for await _ in held.releases[call - 1].stream { break }
            return detail
        }
        model.importTitle = "First Item"
        model.importText = "One sentence only."
        model.importTextItem()
        let firstId = model.selectedItem.id
        let readsBeforePause = held.count
        model.pause() // reloads "First Item" off the main thread; the test holds that read open
        try await pollUntil { held.count > readsBeforePause }
        XCTAssertEqual(held.count, readsBeforePause + 1, "pause must start the one item reload this test holds")

        model.importTitle = "Second Item"
        model.importText = "Another sentence only."
        model.importTextItem()
        let secondId = model.selectedItem.id
        XCTAssertNotEqual(firstId, secondId)

        // The older read has read "First Item" and finishes only now, after the newer item opened, however fast or slow
        // the simulator is. Without the hold it usually finished before the second open, and a reload that published
        // whatever it read passed anyway (#3714). The second open cancels the held reload, which ends its wait; every
        // read is let go as well, in case the open started one of its own.
        held.releaseAll()
        await model.settleItemReload()
        XCTAssertEqual(model.selectedItem.id, secondId, "the older read finished after the newer item opened and must be dropped")
        XCTAssertEqual(model.activePlaybackItemId, secondId)
    }

    /// A read that the test holds open: call N waits for `release(N)` and announces itself on `started`.
    private final class HeldReads: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        let started = AsyncStream<Void>.makeStream()
        let releases = (0..<8).map { _ in AsyncStream<Void>.makeStream() }
        var count: Int { lock.withLock { calls } }
        func next() -> Int { lock.withLock { calls += 1; return calls } }
        func release(_ call: Int) { releases[call - 1].continuation.yield(()) }
        /// Lets every read through, for a tap that may start more reloads than the test counts on.
        func releaseAll() { for call in 1...releases.count { release(call) } }
    }

    private func holdReads(_ held: HeldReads, on model: Gate1AppModel) {
        model.navigationLibraryRead = { store, _ in
            let call = held.next()
            let data = try LibraryReadSnapshot.read(store: store)
            held.started.continuation.yield(())
            for await _ in held.releases[call - 1].stream { break }
            return data
        }
    }

    func testATapReloadOvertakenBySynchronousRowsReadsAgainInsteadOfRestoringOldRows() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let held = HeldReads()
        holdReads(held, on: model)
        var started = held.started.stream.makeAsyncIterator()

        model.refreshLibraryRowsInBackground(mustPublish: true)
        await started.next()
        // A synchronous reload (permanent delete, foreground return) lands while the first read is out; that read is now older.
        model.libraryItems = [LibraryItemRow(id: "newer-item", title: "Newer state", status: "Ready", canDelete: true)]
        held.release(1)
        await started.next()
        held.release(2)
        await model.settleLibraryReload()

        XCTAssertEqual(held.count, 2, "the older read must not publish over the newer rows; the reload reads again")
        let stored = try model.loadLibraryRows(store: store)
        XCTAssertFalse(stored.isEmpty, "the seeded Library has rows, so an empty publish cannot pass")
        XCTAssertEqual(model.libraryItems, stored, "the second read, which saw no change, publishes the stored Library")
    }

    func testATapReloadThatKeepsBeingOvertakenPublishesOnItsThirdRead() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let held = HeldReads()
        holdReads(held, on: model)
        var started = held.started.stream.makeAsyncIterator()

        model.refreshLibraryRowsInBackground(mustPublish: true)
        for call in 1...3 {
            await started.next()
            model.libraryItems = [LibraryItemRow(id: "churn-\(call)", title: "Churn", status: "Ready", canDelete: true)]
            held.release(call)
        }
        await model.settleLibraryReload()

        XCTAssertEqual(held.count, 3, "three reads, then the tap's rows are published whatever moved")
        let stored = try model.loadLibraryRows(store: store)
        XCTAssertFalse(stored.isEmpty, "the seeded Library has rows, so an empty publish cannot pass")
        XCTAssertEqual(model.libraryItems, stored, "the tapped change must show under churn: the stored Library, not the churn rows")
    }

    /// Play, Open session and Resume used to rebuild the whole Library (every article's text) on the main thread
    /// before the playback screen could show (#2505). The sentinel row is replaced only by a reload: a synchronous one
    /// replaces it before the tap returns, a background one only after the main actor next yields.
    private func sentinelRows() -> [LibraryItemRow] {
        [LibraryItemRow(id: "sentinel", title: "Not reloaded yet", status: "Ready", canDelete: true)]
    }

    func testPlayingAnItemReloadsTheLibraryInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.libraryItems = sentinelRows()

        model.startItem(id: "item-pill")
        XCTAssertEqual(model.screen, .playback)
        XCTAssertEqual(model.libraryItems.map(\.id), ["sentinel"], "Play must not read the Library before it returns")

        await model.settleLibraryReload()
        XCTAssertFalse(model.libraryItems.map(\.id).contains("sentinel"), "the background reload publishes the stored Library")
    }

    func testOpeningAndResumingASessionReloadTheLibraryInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        model.pause()
        await model.settleLibraryReload()
        let session = try XCTUnwrap(model.selectedItem.sessions.first)

        model.libraryItems = sentinelRows()
        model.openSession(session)
        XCTAssertEqual(model.screen, .playback)
        XCTAssertEqual(model.libraryItems.map(\.id), ["sentinel"], "Open session must not read the Library before it returns")
        await model.settleLibraryReload()
        XCTAssertFalse(model.libraryItems.map(\.id).contains("sentinel"))

        model.libraryItems = sentinelRows()
        model.resumeSession(session)
        XCTAssertEqual(model.libraryItems.map(\.id), ["sentinel"], "Resume must not read the Library before it returns")
        await model.settleLibraryReload()
        XCTAssertFalse(model.libraryItems.map(\.id).contains("sentinel"))
    }

    func testComingBackToTheForegroundReloadsTheLibraryInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.libraryItems = sentinelRows()

        model.handleAppBecameActive()
        XCTAssertEqual(model.libraryItems.map(\.id), ["sentinel"], "the foreground return must not read the Library before it returns (#2505)")

        await model.settleLibraryReload()
        XCTAssertFalse(model.libraryItems.map(\.id).contains("sentinel"), "the background reload publishes the stored Library")
    }

    func testRebuildingTheEngineForNewSettingsReloadsTheLibraryInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.libraryItems = sentinelRows()

        XCTAssertTrue(model.rebuildEngineForCurrentSettings())
        XCTAssertEqual(model.libraryItems.map(\.id), ["sentinel"], "a settings change must not read the Library before it returns (#2505)")

        await model.settleLibraryReload()
        XCTAssertFalse(model.libraryItems.map(\.id).contains("sentinel"))
    }

    func testABackgroundBrowserTextImportReadsTheLibraryOffTheMainThread() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let held = HeldReads()
        holdReads(held, on: model)
        held.releaseAll()
        let handoff = BrowserTextHandoff(
            captureMode: .markdownFile,
            source: BrowserTextSource(url: "https://example.com/off-main-import", title: "Off main import"),
            text: "A shared article that arrives while the app is in the foreground.",
            contentFormat: .plainText)

        let id = try await model.importBrowserTextInBackgroundOffMain(handoff, structuredDocument: nil)

        XCTAssertGreaterThanOrEqual(held.count, 1, "the import reloads the Library through the off-main read (#2505)")
        XCTAssertTrue(model.libraryItems.contains { $0.id == id }, "the imported item is on the shelf when the import returns")
    }

    /// #2256: a caller already in a `Task` (a shared link's article, an Import Inbox payload, a followed article, a read-later
    /// save) awaits the off-main reload instead of reading the whole Library on the main thread after the write.
    func testAnAwaitedBrowserTextImportReadsTheLibraryOffTheMainThreadAndHasTheRowWhenItReturns() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let held = HeldReads()
        holdReads(held, on: model)
        held.releaseAll()
        model.libraryItems = sentinelRows()
        let handoff = BrowserTextHandoff(
            captureMode: .readablePage,
            source: BrowserTextSource(url: "https://example.com/awaited-import", title: "Awaited import"),
            text: "An article added from a shared link while the app is in the foreground.",
            contentFormat: .plainText)

        let id = try await model.importBrowserTextInBackgroundReloadingOffMain(handoff)

        XCTAssertGreaterThanOrEqual(held.count, 1, "the Library is read through the off-main read, not on the main thread (#2256)")
        XCTAssertTrue(model.libraryItems.contains { $0.id == id }, "the added item is on the shelf when the import returns")
        XCTAssertFalse(model.libraryItems.map(\.id).contains("sentinel"), "the awaited reload replaced the earlier rows")
    }

    func testAPacketsPodcastReadsTheLibraryOffTheMainThreadAndHasTheRowWhenItReturns() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let held = HeldReads()
        holdReads(held, on: model)
        held.releaseAll()
        let audioURL = "https://audio.example/packet-episode.mp3"
        let request = LinkResolutionRequest(
            id: "shared-package-test", inputURL: "https://audio.example/packet-episode", sourceSurface: "spoken_margins_package",
            createdAt: Date())
        let result = LinkResolutionResult(
            requestId: request.id, status: .playable, originalLink: SourceLink(url: audioURL, role: "discovery"),
            selectedCandidate: LinkResolutionCandidate(
                sourceLink: SourceLink(url: audioURL, role: "media"), title: "Packet episode", durationMs: 300_000,
                audioURL: audioURL, confidence: 1))

        let item = try await model.persistResolvedSourceLinkInBackgroundReloadingOffMain(
            request: request, result: result, listenerAdded: false)

        let id = try XCTUnwrap(item?.id)
        XCTAssertGreaterThanOrEqual(held.count, 1, "the Library is read through the off-main read, not on the main thread (#2256)")
        XCTAssertTrue(model.libraryItems.contains { $0.id == id }, "the packet's podcast is on the shelf when the acquisition returns")
    }

    func testTheForegroundAnnouncementSurvivesAnOvertakingReloadAndFiresOnce() {
        let gate = BackgroundRefreshGate()
        XCTAssertFalse(gate.takeAnnouncement(), "nothing asked for one")
        gate.requestAnnouncement()
        _ = gate.beginLibraryReload(mustPublish: false) // the asked reload is overtaken before it publishes
        _ = gate.beginLibraryReload(mustPublish: false)
        XCTAssertTrue(gate.takeAnnouncement(), "the reload that publishes carries the announcement")
        XCTAssertFalse(gate.takeAnnouncement(), "and only once")
    }

    /// A file or link import that reloads the Library off the main thread cancels the foreground return's reload; the
    /// reload that publishes instead must carry what the foreground asked of it (#2774 audit).
    func testAnImportReloadThatOvertakesTheForegroundReloadCarriesItsFollowUps() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        model.backgroundRefresh.requestAnnouncement()

        let published = try await model.reloadLibraryRowsOffMain(store: store)

        XCTAssertTrue(published)
        XCTAssertFalse(model.backgroundRefresh.takeAnnouncement(), "the publishing reload took the foreground's announcement and episode-map check")
    }

    /// Two imports reloading at once: the overtaken one reads again and publishes before it returns, so what it
    /// reports ("Added <title>", read off the rows) finds its row. It never returns early with the rows unpublished.
    func testAnOffMainReloadOvertakenByAnotherOneStillPublishesBeforeItReturns() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let held = HeldReads()
        holdReads(held, on: model)
        var started = held.started.stream.makeAsyncIterator()
        model.libraryItems = sentinelRows()

        let first = Task { @MainActor in try await model.reloadLibraryRowsOffMain(store: store) }
        await started.next()
        let second = Task { @MainActor in try await model.reloadLibraryRowsOffMain(store: store) }
        await started.next()
        held.releaseAll() // the first read is now older than the second reload, which has not published
        let firstPublished = try await first.value
        XCTAssertTrue(firstPublished, "the overtaken reload reads again and publishes before it returns")
        XCTAssertFalse(model.libraryItems.map(\.id).contains("sentinel"), "the rows are on screen when the first call returns")
        _ = try await second.value
        XCTAssertFalse(model.libraryItems.map(\.id).contains("sentinel"))
    }

    func testAnOlderReloadKnowsWhenANewerOneHasAlreadyPublished() {
        let gate = BackgroundRefreshGate()
        let older = gate.beginLibraryReload(mustPublish: true).generation
        let newer = gate.beginLibraryReload(mustPublish: true).generation
        XCTAssertFalse(gate.newerLibraryPublished(than: older), "nothing has published yet")
        gate.libraryWasPublished(generation: newer)
        XCTAssertTrue(gate.newerLibraryPublished(than: older), "the older read must not land over the newer rows")
        XCTAssertFalse(gate.newerLibraryPublished(than: newer))
        gate.libraryWasPublished(generation: older) // a late publish never lowers the mark
        XCTAssertTrue(gate.newerLibraryPublished(than: older))
    }

    /// A reorder in Preparing Audio sets the lists directly and starts no reload, so an import's read that began before
    /// it must not put the old order back (#2775 audit).
    func testAnImportReloadLeavesAPreparingAudioListThatChangedDuringTheRead() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let held = HeldReads()
        holdReads(held, on: model)
        var started = held.started.stream.makeAsyncIterator()

        let reload = Task { @MainActor in try await model.reloadLibraryRowsOffMain(store: store) }
        await started.next()
        let reordered = [RecentlyPreparedAudioRow(id: "job", itemId: "item", title: "Moved by the listener", completedAt: Date(), durationMs: 1)]
        model.recentlyPreparedAudio = reordered
        held.releaseAll()
        _ = try await reload.value

        XCTAssertEqual(model.recentlyPreparedAudio, reordered, "the read began before the change and must not publish the old lists")
    }

    /// A permanent delete reloads the rows on the main thread and starts no reload generation, so an import's read that
    /// began before it is older than the rows on screen and is read again, not published over them (#2775 audit).
    func testAnImportReloadOvertakenBySynchronousRowsReadsAgainInsteadOfRestoringOldRows() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let held = HeldReads()
        holdReads(held, on: model)
        var started = held.started.stream.makeAsyncIterator()

        let reload = Task { @MainActor in try await model.reloadLibraryRowsOffMain(store: store) }
        await started.next()
        model.libraryItems = [LibraryItemRow(id: "newer-item", title: "Newer state", status: "Ready", canDelete: true)]
        held.release(1)
        await started.next()
        held.release(2)
        _ = try await reload.value

        XCTAssertEqual(held.count, 2, "the older read must not publish over the newer rows; the reload reads again")
        let stored = try model.loadLibraryRows(store: store)
        XCTAssertFalse(stored.isEmpty, "the seeded Library has rows, so an empty publish cannot pass")
        XCTAssertEqual(model.libraryItems, stored, "the second read, which saw no change, publishes the stored Library")
    }

    /// An import's third read publishes although a newer reload has started; the tap behind that newer reload still
    /// needs a publish, so the duty passes on to the reload after it (#2775 audit).
    func testAnOlderReloadThatPublishesLeavesTheNewerTapsDutyToPublish() {
        let gate = BackgroundRefreshGate()
        let older = gate.beginLibraryReload(mustPublish: true).generation
        _ = gate.beginLibraryReload(mustPublish: true) // the tap's reload overtakes the older one
        gate.libraryWasPublished(generation: older)
        XCTAssertTrue(gate.beginLibraryReload(mustPublish: false).mustPublish, "the tap's change is still unpublished")
        let newest = gate.beginLibraryReload(mustPublish: false).generation
        gate.libraryWasPublished(generation: newest)
        XCTAssertFalse(gate.beginLibraryReload(mustPublish: false).mustPublish, "the newest reload settles the duty")
    }

    func testSavingALiveSessionReadsTheLibraryAndItemOffTheMainThread() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let held = HeldReads()
        holdReads(held, on: model)
        held.releaseAll()
        let session = LiveSession(id: "live-\(UUID().uuidString)", kind: .meeting, title: "Standup", startedAt: Date(), endedAt: Date())

        let saved = try await model.saveLiveSession(session, transcript: nil, placed: [], recordingURL: nil)
        await model.openSavedLiveSession(saved).value

        XCTAssertGreaterThanOrEqual(held.count, 1, "the Library is read through the off-main read")
        XCTAssertEqual(model.screen, .item)
        XCTAssertEqual(model.selectedItem.title, "Standup")
        XCTAssertTrue(model.libraryItems.contains { $0.id == model.selectedItem.id }, "the saved item is on the shelf")
    }

    /// Importing a file used to read the Library and the opened item on the main thread when it finished (#2505).
    func testFinishingAFileImportReadsTheLibraryAndItemOffTheMainThread() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "spoken-margins-import-reads-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "Off Main Article.md")
        try "# Off Main Article\n\nA short article imported from a file.".write(to: file, atomically: true, encoding: .utf8)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let held = HeldReads()
        holdReads(held, on: model)
        held.releaseAll()

        model.importObsidianMarkdownFiles(urls: [file])
        try await pollUntil(timeout: .seconds(60)) { !model.isImportingSources }

        XCTAssertFalse(model.isImportingSources, "the import finished")
        XCTAssertGreaterThanOrEqual(held.count, 1, "the Library is read through the off-main read")
        XCTAssertEqual(model.selectedItem.title, "Off Main Article")
        XCTAssertTrue(model.libraryItems.contains { $0.id == model.selectedItem.id }, "the imported item is on the shelf")
    }

    /// A transcript finishing for the playing item used to read the Library and the item on the main thread (#2505).
    func testAttachingATranscriptReloadsTheLibraryAndItemInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        await model.settleLibraryReload()
        model.libraryItems = sentinelRows()

        model.attachSourceTranscriptTimeline(
            TranscriptTimeline(
                segments: [MediaTimelineSegment(id: "segment-1", startMs: 0, endMs: 2_000, text: "Transcript text")],
                chapters: [],
                durationMs: 2_000),
            itemId: "item-pill")
        XCTAssertEqual(model.libraryItems.map(\.id), ["sentinel"], "a finished transcript must not read the Library before it returns")

        await model.settleLibraryReload()
        XCTAssertFalse(model.libraryItems.map(\.id).contains("sentinel"), "the background reload publishes the stored Library")
        XCTAssertEqual(model.selectedItem.id, "item-pill")
    }

    /// A transcript job ending (here a failed retry) used to read the whole item on the main thread (#2505). The
    /// Margin's row is patched at once; the item screen follows from the background read.
    func testAFinishedTranscriptionJobRefreshesTheItemInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        await model.settleLibraryReload()
        model.beginWrittenMargin()
        model.saveWrittenMargin(text: "A thought to transcribe")
        await model.settleItemReload() // the save reloads the item off the main thread (#2505)
        let margin = try XCTUnwrap(model.selectedItem.interjections.first)
        model.selectedItem.interjections = []

        model.recordFailedRetry(of: margin, failure: "no speech", diagnostic: "no_speech")
        XCTAssertTrue(model.selectedItem.interjections.isEmpty, "the job's end must not read the item before it returns")

        await model.settleItemReload()
        XCTAssertEqual(model.selectedItem.interjections.map(\.id), [margin.id], "the background read shows the Margin")
    }

    /// Deleting the open item used to decode the replacement item on the main thread before the tap returned (#2505).
    /// The screen is Home meanwhile; the replacement's detail follows from a background read, and a newer selection wins.
    func testDeletingTheOpenItemReadsTheReplacementInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.importTitle = "Second Item"
        model.importText = "A second article that stays on the shelf."
        model.importTextItem(startListening: false)
        model.openItem(id: "item-pill")
        await model.settleLibraryReload()
        XCTAssertEqual(model.activeItemId, "item-pill")

        model.moveItemToTrash(id: "item-pill")
        XCTAssertNotEqual(model.activeItemId, "item-pill")
        XCTAssertTrue(model.selectedItem.id.isEmpty, "the delete must not read the replacement before it returns")

        await model.settleItemReload()
        XCTAssertFalse(model.activeItemId.isEmpty)
        XCTAssertEqual(model.selectedItem.id, model.activeItemId, "the background read selects the replacement")
        XCTAssertNil(model.lastError)
    }

    /// Saving or cancelling a written Margin used to read the whole item on the main thread before the sheet could
    /// close (#2505). The Margin's row still appears at once through the Margin rows; the item screen follows from
    /// the background read, which a test can wait for.
    func testSavingAWrittenMarginReloadsTheItemInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        await model.settleItemReload()
        model.selectedItem.interjections = []
        model.beginWrittenMargin()

        model.saveWrittenMargin(text: "Typed while listening")
        XCTAssertTrue(model.selectedItem.interjections.isEmpty, "the save must not read the item before it returns")

        await model.settleItemReload()
        XCTAssertEqual(model.selectedItem.interjections.map(\.displayText), ["Typed while listening"],
                       "the background read shows the saved Margin")
    }

    func testCancellingAWrittenMarginReloadsTheItemInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        await model.settleItemReload()
        model.beginWrittenMargin()
        model.saveWrittenMargin(text: "Kept")
        await model.settleItemReload()
        let kept = model.selectedItem.interjections
        XCTAssertEqual(kept.count, 1)
        model.selectedItem.interjections = []
        model.beginWrittenMargin()

        model.cancelWrittenMargin()
        XCTAssertTrue(model.selectedItem.interjections.isEmpty, "the cancel must not read the item before it returns")

        await model.settleItemReload()
        XCTAssertEqual(model.selectedItem.interjections.map(\.id), kept.map(\.id), "the background read restores the stored Margins")
    }

    /// Starring, annotating, deleting and restoring a Margin used to read the whole item on the main thread before the
    /// tap returned (#2505). The Margin's row is patched at once; the item screen follows from the background read.
    func testCuratingAMarginReloadsTheItemInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        await model.settleItemReload()
        model.beginWrittenMargin()
        model.saveWrittenMargin(text: "Worth keeping")
        await model.settleItemReload()
        let margin = try XCTUnwrap(model.selectedItem.interjections.first)
        XCTAssertNotEqual(margin.isStarredForSharing, true)

        model.setStarredForSharing(margin, starred: true, place: .detail)
        // The star shows at once, from the Margin the one-row write returned: Share reads the selected item, and a Margin
        // starred a moment ago must start selected (#4173). The item itself is still read in the background, not here (#2505).
        XCTAssertEqual(model.selectedItem.interjections.first?.isStarredForSharing, true, "the star shows before any reload")
        await model.settleItemReload()
        XCTAssertEqual(model.selectedItem.interjections.first?.isStarredForSharing, true, "the background read keeps the star")

        model.setInterjectionPrivateSharingNote(margin.id, note: "For Sam")
        XCTAssertNil(model.selectedItem.interjections.first?.privateSharingNote, "the note must not read the item before it returns")
        await model.settleItemReload()
        XCTAssertEqual(model.selectedItem.interjections.first?.privateSharingNote, "For Sam")

        model.deleteInterjection(margin)
        XCTAssertEqual(model.selectedItem.interjections.map(\.id), [margin.id], "the delete must not read the item before it returns")
        await model.settleItemReload()
        XCTAssertTrue(model.selectedItem.interjections.isEmpty, "the background read drops the deleted Margin")
    }

    /// Undoing a deleted Margin and adding one from Shortcuts used to read the whole item on the main thread before the
    /// tap or the intent returned (#2505). The Margins list is patched at once; the item screen follows.
    func testUndoingAMarginDeleteReloadsTheItemInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        await model.settleItemReload()
        model.beginWrittenMargin()
        model.saveWrittenMargin(text: "Deleted, then brought back")
        await model.settleItemReload()
        let margin = try XCTUnwrap(model.selectedItem.interjections.first)
        model.deleteInterjection(margin)
        await model.settleItemReload()
        XCTAssertTrue(model.selectedItem.interjections.isEmpty)

        model.restoreDeletedMargin(margin)
        XCTAssertTrue(model.selectedItem.interjections.isEmpty, "the undo must not read the item before it returns")

        await model.settleItemReload()
        XCTAssertEqual(model.selectedItem.interjections.map(\.id), [margin.id], "the background read shows the restored Margin")
    }

    func testAddingAMarginFromShortcutsReloadsTheOpenItemInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        await model.settleItemReload()
        model.selectedItem.interjections = []

        _ = try model.addWrittenMarginToStoredItem(id: "item-pill", text: "Added from Shortcuts")
        XCTAssertTrue(model.selectedItem.interjections.isEmpty, "the intent must not read the item before it returns")

        await model.settleItemReload()
        XCTAssertEqual(model.selectedItem.interjections.map(\.displayText), ["Added from Shortcuts"])
    }

    /// Importing a pasted assistant response used to read the whole item on the main thread before playback started
    /// (#2505). The turn shows on the item screen when the background read lands.
    func testImportingAPastedResponseReloadsTheItemInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        await model.settleItemReload()
        let turnsBefore = model.selectedItem.turns

        model.pastedAssistantResponse = "A pasted response that is long enough to become a turn."
        model.importPastedAssistantResponse(autoPlay: false)
        XCTAssertEqual(model.selectedItem.turns, turnsBefore, "the import must not read the item before it returns")

        await model.settleItemReload()
        XCTAssertGreaterThan(model.selectedItem.turns.count, turnsBefore.count, "the background read shows the imported turn")
    }

    func testATranscriptForAnotherItemNeverRetargetsThePlaybackScreen() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.importTitle = "Other Item" // the seed holds one item; the transcript arrives for a second
        model.importText = "A second article, not the one playing."
        model.importTextItem()
        let other = try XCTUnwrap(model.libraryItems.first { $0.id != "item-pill" }?.id)
        model.startItem(id: "item-pill")
        await model.settleLibraryReload()
        let sessionID = model.snapshot.sessionId

        model.attachSourceTranscriptTimeline(
            TranscriptTimeline(
                segments: [MediaTimelineSegment(id: "segment-1", startMs: 0, endMs: 2_000, text: "Other text")],
                chapters: [],
                durationMs: 2_000),
            itemId: other)
        await model.settleLibraryReload()

        XCTAssertEqual(model.selectedItem.id, "item-pill")
        XCTAssertEqual(model.snapshot.sessionId, sessionID)
    }

    func testASkipThatFinishesTheItemShowsTheFinishedSessionAtOnce() throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.importTitle = "Short Item"
        model.importText = "One sentence only."
        model.importTextItem()
        model.skipUnit = "section"
        model.skipForward()

        XCTAssertEqual(model.snapshot.sourceProgressPercent, 100)
        let shown = try XCTUnwrap(model.selectedItem.sessions.last)
        XCTAssertEqual(shown.completionPercent, 100, "Resume and Play read the finished session off the item at once, not after a background read")
    }

    /// #2098: Resume rebuilt the whole item screen from SQLite on the main thread before the tap returned, so the
    /// play icon waited for it; Pause already reloaded in the background. The sentinel title is replaced only by a reload.
    func testResumingReloadsTheItemInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        model.pause()
        await model.settleItemReload()
        let storedTitle = model.selectedItem.title
        model.selectedItem.title = "Not reloaded yet"

        model.resumePlayback()
        XCTAssertTrue(model.snapshot.status.isPlaybackActive)
        XCTAssertEqual(model.selectedItem.title, "Not reloaded yet", "Resume must not read the item before it returns")

        await model.settleItemReload()
        XCTAssertEqual(model.selectedItem.title, storedTitle, "the background reload publishes the stored item")
    }

    /// A Lock Screen, headphone or CarPlay command used to rebuild the whole item screen from SQLite on the main thread
    /// before it returned (#2505). Only a command that finishes the item reloads on the spot.
    func testACompactCommandReloadsTheItemInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        await model.settleItemReload()
        let storedTitle = model.selectedItem.title
        model.selectedItem.title = "Not reloaded yet"

        model.performGate2CompactCommand(.pause)
        XCTAssertEqual(model.selectedItem.title, "Not reloaded yet", "a compact command must not read the item before it returns")

        await model.settleItemReload()
        XCTAssertEqual(model.selectedItem.title, storedTitle, "the background reload publishes the stored item")
    }

    /// A speech or voice change stops the narration and rebuilds the engine. Neither reads the item on the main
    /// thread any more (#2505).
    func testChangingTheVoiceReloadsTheItemInTheBackground() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        await model.settleItemReload()
        let storedTitle = model.selectedItem.title
        model.selectedItem.title = "Not reloaded yet"

        XCTAssertTrue(model.rebuildEngineForCurrentSettings())
        XCTAssertEqual(model.selectedItem.title, "Not reloaded yet", "an engine rebuild must not read the item before it returns")

        await model.settleItemReload()
        XCTAssertEqual(model.selectedItem.title, storedTitle)
    }

    // MARK: Opening an item from a tap (#2505)

    func testAnOpenFromATapIsIndependentOfItemReloads() {
        let gate = BackgroundRefreshGate()
        let open = gate.beginOpen()
        _ = gate.beginItem()
        gate.selectionWasAssigned()
        XCTAssertTrue(gate.isCurrentOpen(open), "a reload of the item on screen must not drop the tap's open")
        _ = gate.beginOpen()
        XCTAssertFalse(gate.isCurrentOpen(open), "a newer open overtakes the older one")
    }

    /// The tap returns at once, the Library stays on screen while the item is read, and the item shows once read.
    func testAnOpenTapShowsTheItemOnceItIsRead() async throws {
        let (model, firstId, secondId) = twoItemModel()
        XCTAssertEqual(model.selectedItem.id, secondId)
        model.openHome()

        model.openItemFromTap(id: firstId)
        XCTAssertEqual(model.screen, .home, "the screen the tap came from stays until the item is read")
        await model.settleItemOpen()

        XCTAssertEqual(model.screen, .item)
        XCTAssertEqual(model.selectedItem.id, firstId)
        XCTAssertEqual(model.activeItemId, firstId)
    }

    func testTheNewerOfTwoTapsIsTheItemShown() async throws {
        let (model, firstId, secondId) = twoItemModel()
        model.openHome()
        model.openItemFromTap(id: secondId)
        model.openItemFromTap(id: firstId)
        await model.settleItemOpen()
        XCTAssertEqual(model.selectedItem.id, firstId)
        XCTAssertEqual(model.screen, .item)
    }

    func testLeavingTheScreenBeforeTheItemIsReadDropsTheOpen() async throws {
        let (model, firstId, _) = twoItemModel()
        model.openHome()
        model.openItemFromTap(id: firstId)
        model.showSettingsTab()
        let screenAfterLeaving = model.screen
        await model.settleItemOpen()
        XCTAssertEqual(model.screen, screenAfterLeaving, "a late open must not pull the listener back to the item")
        XCTAssertNotEqual(model.activeItemId, firstId)
    }

    /// A tab chosen on the tab bar never reaches `screen` or `openHome`; the tab bar reports the move instead.
    func testMovingOnFromTheTabBarBeforeTheItemIsReadDropsTheOpen() async throws {
        let (model, firstId, _) = twoItemModel()
        model.openHome()
        model.openItemFromTap(id: firstId)
        model.listenerMovedOnFromTap()
        await model.settleItemOpen()
        XCTAssertEqual(model.screen, .home, "a late open must not cover the tab the listener chose")
        XCTAssertNotEqual(model.activeItemId, firstId)
    }

    func testAnOpenFromCodeOvertakesATapStillReading() async throws {
        let (model, firstId, secondId) = twoItemModel()
        model.openHome()
        model.openItemFromTap(id: firstId)
        model.openItem(id: secondId) // a share or an import shows its item at once
        await model.settleItemOpen()
        XCTAssertEqual(model.selectedItem.id, secondId)
        XCTAssertEqual(model.activeItemId, secondId)
    }

    private func twoItemModel() -> (Gate1AppModel, String, String) {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.importTitle = "First Item"
        model.importText = "One sentence only."
        model.importTextItem()
        let firstId = model.selectedItem.id
        model.importTitle = "Second Item"
        model.importText = "Another sentence only."
        model.importTextItem()
        return (model, firstId, model.selectedItem.id)
    }
}
