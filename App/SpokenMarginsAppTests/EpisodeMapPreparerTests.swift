import Combine
import CryptoKit
import SessionKit
import SessionKitAudio
import SessionKitPersistence
import XCTest
@testable import SpokenMarginsApp

/// #957: private episode map preparation, run for real. The library is a temporary SQLite file, the audio is a
/// real file on disk, and only the services that are expensive or need the device (the transcriber, the
/// on-device model) are replaced. The fixture is 30 s long, shorter than the first fingerprint window, so no
/// ShazamKit work happens; the other stages run as they do on a phone.
@MainActor
final class EpisodeMapPreparerTests: XCTestCase {
    private struct Fixture {
        let model: Gate1AppModel
        let store: SQLiteSessionStore
        let itemId: String
        let audioURL: URL
        let transcriber: ScriptedEpisodeTranscriber
    }

    private func makeFixture(
        hangFirstTranscription: Bool = false,
        modelClient: any LocalFoundationModelClient = UnavailableFoundationModel(),
        timeline: TranscriptTimeline? = nil
    ) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "p957-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let itemId = "p957-\(UUID().uuidString)"
        let audioURL = root.appending(path: "episode.mp3")
        try Data((0..<2_048).map { UInt8($0 % 251) }).write(to: audioURL)
        let transcriber = ScriptedEpisodeTranscriber(hangFirstCall: hangFirstTranscription)
        if let timeline { transcriber.timeline = timeline }
        let model = Gate1AppModel(
            audioPlaybackClient: NoopAudioPlaybackClient(),
            sourceTranscriptionClient: transcriber,
            localFoundationModelClient: modelClient,
            databaseURLOverride: root.appending(path: "library.sqlite")
        )
        model.resetAndSeed()
        let store = try model.libraryStoreForTesting()
        try store.saveItem(Item(
            id: itemId, title: "P957 episode", mediaType: TargetType.transcriptBackedMedia.rawValue, text: nil,
            externalReference: nil, status: "ready",
            media: ItemMedia(sourceType: .nativeMediaFile, url: audioURL.absoluteString, durationMs: 30_000)
        ))
        addTeardownBlock { @MainActor in
            // The map folder is under the app's real Application Support, so every item id is unique to one run.
            model.removeEpisodeMapArtifacts(itemId: itemId)
            try? FileManager.default.removeItem(at: root)
        }
        return Fixture(model: model, store: store, itemId: itemId, audioURL: audioURL, transcriber: transcriber)
    }

    private func waitUntil(_ description: String, _ condition: () -> Bool) async throws {
        try await pollUntil { condition() }
        XCTAssertTrue(condition(), description)
    }

    // MARK: a run that completes

    func testAFullRunSavesTheMapInStageOrderAndLeavesNothingBehind() async throws {
        let fixture = try makeFixture()
        let model = fixture.model, store = fixture.store, itemId = fixture.itemId
        let stageAtTranscription = StageBox()
        fixture.transcriber.onCall = {
            stageAtTranscription.stage = (try? store.loadEpisodeMapPreparationJobs())?.first { $0.itemId == itemId }?.stage
        }

        model.prepareEpisodeMap(itemId: itemId)
        XCTAssertEqual(model.episodeMapPreparationStatus, "Preparing")
        XCTAssertEqual(model.episodeMapPreparationItemId, itemId)
        XCTAssertTrue(
            model.diagnostics["episodeMapPreparation:\(itemId)"]?.hasPrefix(
                "started:trigger=listener_request:policy=explicit:stage=verify_source:unit=0:heat="
            ) == true,
            model.diagnostics["episodeMapPreparation:\(itemId)"] ?? "nil"
        )
        let task = try XCTUnwrap(model.episodeMapPreparationTask)
        await task.value

        XCTAssertEqual(stageAtTranscription.stage, .transcribe, "the job was saved at the transcribe stage before the transcriber ran")
        XCTAssertEqual(model.episodeMapPreparationStatus, "Fingerprint map ready; scene summaries unavailable")
        XCTAssertNil(model.episodeMapPreparationTask)
        XCTAssertNil(model.episodeMapPreparationItemId)
        XCTAssertEqual(try store.loadEpisodeMapPreparationJobs(), [], "a finished job is deleted")

        let timeline = fixture.transcriber.timeline
        let drafts = EpisodeSceneSegmenter.makeDrafts(timeline: timeline)
        XCTAssertFalse(drafts.isEmpty)
        XCTAssertEqual(
            model.diagnostics["episodeMapPreparation:\(itemId)"],
            "complete:landmarks=0:scenes=\(drafts.count):transcript_deleted"
        )

        let digest = SHA256.hash(data: try Data(contentsOf: fixture.audioURL)).map { String(format: "%02x", $0) }.joined()
        let spine = try XCTUnwrap(store.loadEditionFingerprintSpine(itemId: itemId))
        XCTAssertEqual(spine.id, "episode-spine-\(itemId)")
        XCTAssertEqual(spine.producingEditionDurationMs, 30_000)
        XCTAssertEqual(spine.producingEditionSHA256, digest)
        XCTAssertEqual(spine.landmarks, [])

        let sketch = try XCTUnwrap(store.loadTranscriptPhraseSketch(itemId: itemId))
        XCTAssertEqual(sketch.id, "episode-sketch-\(itemId)")

        let proposal = try XCTUnwrap(store.loadPortableListeningMapProposals(itemId: itemId).first)
        XCTAssertEqual(proposal.id, "episode-map-proposal-\(itemId)")
        XCTAssertEqual(proposal.generator, "deterministic-scene-boundaries.v1")
        XCTAssertEqual(proposal.scenes.map(\.id), drafts.map(\.id))
        XCTAssertTrue(proposal.scenes.allSatisfy { $0.summaryText == nil && $0.eligibility == .unknown })

        let projection = try XCTUnwrap(store.loadResolvedListeningMapProjection(itemId: itemId))
        XCTAssertEqual(projection.id, "episode-projection-\(itemId)")
        XCTAssertEqual(projection.proposalId, proposal.id)
        XCTAssertEqual(projection.recipientEditionSHA256, digest)
        XCTAssertEqual(projection.algorithmVersion, "episode-projection.exact-edition.v1")

        let transient = try model.episodeMapDirectory(itemId: itemId).appending(path: "Transient")
        XCTAssertFalse(FileManager.default.fileExists(atPath: transient.path), "the transcript is deleted once the map is saved")
        XCTAssertTrue(try store.loadOwnedOfflineAssets().filter { $0.itemId == itemId }.isEmpty, "no asset rows are left for the item")
    }

    // MARK: chapter summaries (#2060)

    private static let chapterTalk = Array(repeating: "the long conversation about how a small town keeps its library open", count: 5)
        .joined(separator: " and ")

    private func saveChapters(_ store: SQLiteSessionStore, itemId: String) throws {
        try store.saveTranscriptTimeline(SourceTranscriptTimeline(
            id: "publisher-\(itemId)", itemId: itemId, createdAt: Date(timeIntervalSince1970: 5),
            timeline: TranscriptTimeline(segments: [], chapters: [
                MediaTimelineChapter(id: "intro", title: "Cold open", startMs: 0, transcriptSegmentId: "seg-1"),
                MediaTimelineChapter(id: "talk", title: "The talk", startMs: 12_000, transcriptSegmentId: "seg-2"),
            ], durationMs: 30_000)))
    }

    /// One scene per publisher chapter with the publisher's titles; a chapter under 40 words gets no sentence; the card's
    /// progress ends done with the sentence it showed, and no failure or download banner is involved.
    func testAChapterRunWritesOneSentencePerChapterUnderThePublishersTitles() async throws {
        let fixture = try makeFixture(
            modelClient: ChapterSentenceModel(),
            timeline: TranscriptTimeline(segments: [
                .init(id: "seg-1", startMs: 0, endMs: 12_000, text: "Welcome back to the show"),
                .init(id: "seg-2", startMs: 12_000, endMs: 30_000, text: Self.chapterTalk),
            ], chapters: [], durationMs: 30_000))
        try saveChapters(fixture.store, itemId: fixture.itemId)

        fixture.model.prepareEpisodeMap(itemId: fixture.itemId)
        XCTAssertEqual(fixture.model.episodeMapPreparer.chapterProgress[fixture.itemId]?.stage, .transcribing)
        await (try XCTUnwrap(fixture.model.episodeMapPreparationTask)).value

        let proposal = try XCTUnwrap(fixture.store.loadPortableListeningMapProposals(itemId: fixture.itemId).first)
        XCTAssertEqual(proposal.scenes.map(\.id), ["intro-scene-1", "talk-scene-1"])
        XCTAssertEqual(proposal.scenes.map(\.title), ["Cold open", "The talk"], "the model's own title is discarded")
        XCTAssertNil(proposal.scenes[0].summaryText, "five words is too little speech")
        XCTAssertEqual(proposal.scenes[0].eligibilityReason, ChapterFollowingMap.tooLittleSpeechReason)
        XCTAssertEqual(proposal.scenes[1].summaryText, ChapterSentenceModel.sentence)
        XCTAssertEqual(proposal.scenes[1].eligibility, .eligible)
        let progress = try XCTUnwrap(fixture.model.episodeMapPreparer.chapterProgress[fixture.itemId])
        XCTAssertEqual(progress.stage, .done)
        XCTAssertEqual(progress.decided, 2)
        XCTAssertEqual(progress.summaries, ["talk": ChapterSentenceModel.sentence])
        XCTAssertTrue(ChapterFollowingMap.follows(
            proposal: proposal, projection: nil,
            publisherChapters: try fixture.store.loadTranscriptTimelineChapters(itemId: fixture.itemId)))
    }

    /// A chapter the model never answered (busy on both tries) is saved as undecided, and the run ends Try again, not
    /// done, though another chapter got its sentence (audit on c42eeac).
    func testAChapterTheModelNeverAnsweredKeepsTheRetry() async throws {
        let talk = Self.chapterTalk
        let fixture = try makeFixture(
            modelClient: BusyAfterFirstChapterModel(),
            timeline: TranscriptTimeline(segments: [
                .init(id: "seg-1", startMs: 0, endMs: 12_000, text: talk),
                .init(id: "seg-2", startMs: 12_000, endMs: 30_000, text: talk),
            ], chapters: [], durationMs: 30_000))
        try saveChapters(fixture.store, itemId: fixture.itemId)

        fixture.model.prepareEpisodeMap(itemId: fixture.itemId)
        await (try XCTUnwrap(fixture.model.episodeMapPreparationTask)).value

        let proposal = try XCTUnwrap(fixture.store.loadPortableListeningMapProposals(itemId: fixture.itemId).first)
        XCTAssertEqual(proposal.scenes[0].summaryText, ChapterSentenceModel.sentence)
        XCTAssertNil(proposal.scenes[1].summaryText)
        XCTAssertEqual(proposal.scenes[1].eligibilityReason, ChapterFollowingMap.modelFailedReason)
        XCTAssertEqual(fixture.model.episodeMapPreparer.chapterProgress[fixture.itemId]?.stage, .stopped(.other))
        XCTAssertEqual(ChapterFollowingMap.savedStop(proposal), .other)
    }

    /// A tap on another chaptered episode while a map runs says so on that episode's card, with no banner.
    func testAChapterTapWhileAnotherMapRunsStopsAsBusy() async throws {
        let fixture = try makeFixture(hangFirstTranscription: true, modelClient: ChapterSentenceModel())
        let other = "\(fixture.itemId)-other"
        try fixture.store.saveItem(Item(
            id: other, title: "Other episode", mediaType: TargetType.transcriptBackedMedia.rawValue, text: nil,
            externalReference: nil, status: "ready",
            media: ItemMedia(sourceType: .nativeMediaFile, url: fixture.audioURL.absoluteString, durationMs: 30_000)))
        try saveChapters(fixture.store, itemId: other)

        fixture.model.prepareEpisodeMap(itemId: fixture.itemId)
        fixture.model.prepareEpisodeMap(itemId: other)
        XCTAssertEqual(fixture.model.episodeMapPreparer.chapterProgress[other]?.stage, .stopped(.busy))
        XCTAssertEqual(fixture.model.episodeMapPreparationItemId, fixture.itemId, "the first run goes on")
        fixture.model.episodeMapPreparer.cancel(itemId: fixture.itemId)
        await fixture.model.episodeMapPreparationTask?.value
        fixture.model.removeEpisodeMapArtifacts(itemId: other)
    }

    /// A double tap, or a tap while the While Charging pass holds the same episode, is one run with no warning.
    func testASecondChapterTapOnTheSameEpisodeIsTheSameRun() async throws {
        let fixture = try makeFixture(hangFirstTranscription: true, modelClient: ChapterSentenceModel())
        try saveChapters(fixture.store, itemId: fixture.itemId)
        fixture.model.prepareEpisodeMap(itemId: fixture.itemId)
        let task = try XCTUnwrap(fixture.model.episodeMapPreparationTask)
        let messageBefore = fixture.model.statusMessage
        fixture.model.prepareEpisodeMap(itemId: fixture.itemId)
        XCTAssertEqual(fixture.model.statusMessage, messageBefore, "no busy warning")
        XCTAssertEqual(fixture.model.episodeMapPreparer.chapterProgress[fixture.itemId]?.stage, .transcribing)
        fixture.model.episodeMapPreparer.cancel(itemId: fixture.itemId)
        await task.value
        XCTAssertNil(fixture.model.episodeMapPreparer.chapterProgress[fixture.itemId], "a cancel shows nothing")
    }

    // MARK: an item that is not there

    /// The start reads the item's summary now, not the whole item (#2507); a missing item must still fail the same way
    /// (`loadItem` threw), with no job saved and no run started.
    func testAnItemThatIsNotThereFailsTheStartAndSavesNoJob() throws {
        let fixture = try makeFixture()

        fixture.model.prepareEpisodeMap(itemId: "p957-no-such-item")

        XCTAssertEqual(fixture.model.episodeMapPreparationStatus, "Failed")
        XCTAssertNil(fixture.model.episodeMapPreparationTask)
        XCTAssertEqual(try fixture.store.loadEpisodeMapPreparationJobs(), [], "no job is saved for an item that does not exist")
    }

    // MARK: cancellation and restart

    func testCancellingAnotherItemLeavesTheRunAloneAndCancellingTheItemRecordsACancelledJob() async throws {
        let fixture = try makeFixture(hangFirstTranscription: true)
        let model = fixture.model, store = fixture.store, itemId = fixture.itemId

        model.prepareEpisodeMap(itemId: itemId)
        let task = try XCTUnwrap(model.episodeMapPreparationTask)
        try await waitUntil("the run reaches the transcriber") { model.episodeMapPreparationStatus == "Transcribing on device" }

        // One run at a time: a second request for any item is turned away and starts nothing.
        model.prepareEpisodeMap(itemId: "another-item")
        XCTAssertEqual(model.statusMessage, "An episode map is already being prepared.")

        // `cancel(itemId:)` calls `task?.cancel()` on the main actor before it returns, so the run's flag has already
        // flipped, or been left alone, by the next line. There is no later moment to wait for.
        model.episodeMapPreparer.cancel(itemId: "another-item")
        XCTAssertFalse(task.isCancelled, "cancelling a different item must not cancel this run")
        XCTAssertEqual(model.episodeMapPreparationStatus, "Transcribing on device")

        model.episodeMapPreparer.cancel(itemId: itemId)
        await task.value

        XCTAssertEqual(model.episodeMapPreparationStatus, "Cancelled")
        XCTAssertNil(model.episodeMapPreparationTask)
        XCTAssertNil(model.episodeMapPreparationItemId)
        let job = try XCTUnwrap(store.loadEpisodeMapPreparationJobs().first { $0.itemId == itemId })
        XCTAssertTrue(job.isCancelled)
        XCTAssertEqual(job.lastFailureCode, "cancelled")
        XCTAssertEqual(job.stage, .transcribe)
        let calls = await fixture.transcriber.callCount()
        XCTAssertEqual(calls, 1, "the refused second request never reached the transcriber")
        XCTAssertNil(try store.loadEditionFingerprintSpine(itemId: itemId), "a cancelled run publishes nothing")
    }

    func testTheNextRequestAfterACancelIgnoresTheCancelledJobAndRunsFromTheStart() async throws {
        let fixture = try makeFixture(hangFirstTranscription: true)
        let model = fixture.model, store = fixture.store, itemId = fixture.itemId

        model.prepareEpisodeMap(itemId: itemId)
        let first = try XCTUnwrap(model.episodeMapPreparationTask)
        try await waitUntil("the run reaches the transcriber") { model.episodeMapPreparationStatus == "Transcribing on device" }
        model.episodeMapPreparer.cancel(itemId: itemId)
        await first.value
        XCTAssertTrue(try XCTUnwrap(store.loadEpisodeMapPreparationJobs().first).isCancelled)

        model.prepareEpisodeMap(itemId: itemId)
        let second = try XCTUnwrap(model.episodeMapPreparationTask)
        await second.value

        XCTAssertEqual(model.episodeMapPreparationStatus, "Fingerprint map ready; scene summaries unavailable")
        XCTAssertEqual(try store.loadEpisodeMapPreparationJobs(), [], "the new job finished and was deleted")
        XCTAssertNotNil(try store.loadEditionFingerprintSpine(itemId: itemId))
        let calls = await fixture.transcriber.callCount()
        XCTAssertEqual(calls, 2, "the cancelled run left no transcript to reuse, so the second run transcribed again")
    }

    // MARK: heat and background time pause the job instead of cancelling it (#2092)

    func testSeriousHeatDuringTranscriptionPausesTheRunAndTheNextPassFinishesIt() async throws {
        let fixture = try makeFixture(hangFirstTranscription: true)
        let model = fixture.model, store = fixture.store, itemId = fixture.itemId
        let device = DeviceBox()
        model.preparationSeams.deviceConditions = { device.conditions }
        model.episodeMapPreparer.heatCheckInterval = .milliseconds(10)

        model.prepareEpisodeMap(itemId: itemId)
        try await waitUntil("the run reaches the transcriber") { model.episodeMapPreparationStatus == "Transcribing on device" }
        device.conditions = SpeechEngineConditions(thermal: .serious)
        try await waitUntil("serious heat pauses the run mid-transcription") {
            model.episodeMapPreparationStatus == "Paused while the phone is warm"
        }
        try await waitUntil("the run ends") { model.episodeMapPreparationTask == nil }

        let job = try XCTUnwrap(store.loadEpisodeMapPreparationJobs().first { $0.itemId == itemId })
        XCTAssertFalse(job.isCancelled, "a heat pause keeps the job for a later pass")
        XCTAssertEqual(job.lastFailureCode, "paused:heat_serious")
        XCTAssertEqual(job.stage, .transcribe)
        XCTAssertTrue(
            model.diagnostics["episodeMapPreparation:\(itemId)"]?.hasPrefix("paused:heat_serious:stage=transcribe:at=") == true,
            model.diagnostics["episodeMapPreparation:\(itemId)"] ?? "nil"
        )
        XCTAssertNil(try store.loadEditionFingerprintSpine(itemId: itemId), "a paused run publishes nothing")

        device.conditions = SpeechEngineConditions(thermal: .fair)
        model.prepareEpisodeMap(itemId: itemId, policy: job.policy, trigger: .backgroundPass)
        XCTAssertTrue(
            model.diagnostics["episodeMapPreparation:\(itemId)"]?.hasPrefix(
                "started:trigger=background_pass:policy=explicit:stage=transcribe:unit=0:heat=fair:at="
            ) == true,
            model.diagnostics["episodeMapPreparation:\(itemId)"] ?? "nil"
        )
        XCTAssertNil(model.diagnostics["episodeMapPreparationInterrupted:\(itemId)"], "the pause was recorded, so it is no interruption")
        await (try XCTUnwrap(model.episodeMapPreparationTask)).value
        XCTAssertEqual(model.episodeMapPreparationStatus, "Fingerprint map ready; scene summaries unavailable")
        XCTAssertEqual(try store.loadEpisodeMapPreparationJobs(), [], "the resumed job finished and was deleted")
    }

    func testIOSEndingBackgroundTimePausesTheJobInsteadOfCancellingIt() async throws {
        let fixture = try makeFixture(hangFirstTranscription: true)
        let model = fixture.model, store = fixture.store, itemId = fixture.itemId

        model.prepareEpisodeMap(itemId: itemId, trigger: .backgroundPass)
        let task = try XCTUnwrap(model.episodeMapPreparationTask)
        try await waitUntil("the run reaches the transcriber") { model.episodeMapPreparationStatus == "Transcribing on device" }
        model.episodeMapPreparer.pause(.backgroundTimeExpired)
        await task.value

        let job = try XCTUnwrap(store.loadEpisodeMapPreparationJobs().first { $0.itemId == itemId })
        XCTAssertFalse(job.isCancelled, "the background pass can pick it up again")
        XCTAssertEqual(job.lastFailureCode, "paused:background_time_expired")
        XCTAssertEqual(
            BackgroundPreparationPlanner.eligibleEpisodeJobs([job], episodePolicy: .off, hasLocalAudio: { _ in true }),
            [job]
        )
        XCTAssertTrue(
            model.diagnostics["episodeMapPreparation:\(itemId)"]?.hasPrefix("paused:background_time_expired:stage=transcribe:at=") == true,
            model.diagnostics["episodeMapPreparation:\(itemId)"] ?? "nil"
        )
    }

    /// Audit on #2093: a pause and the listener's stop can both land before the transcriber unwinds. The listener's
    /// stop must win in either order, or a map they removed comes back as a live job.
    func testTheListenersCancelWinsOverAPauseInEitherOrder() async throws {
        for pauseFirst in [true, false] {
            let fixture = try makeFixture(hangFirstTranscription: true)
            let model = fixture.model, store = fixture.store, itemId = fixture.itemId

            model.prepareEpisodeMap(itemId: itemId)
            let task = try XCTUnwrap(model.episodeMapPreparationTask)
            try await waitUntil("the run reaches the transcriber") { model.episodeMapPreparationStatus == "Transcribing on device" }
            if pauseFirst {
                model.episodeMapPreparer.pause(.heat(.serious))
                model.episodeMapPreparer.cancel(itemId: itemId)
            } else {
                model.episodeMapPreparer.cancel(itemId: itemId)
                model.episodeMapPreparer.pause(.heat(.serious))
            }
            await task.value

            let order = pauseFirst ? "pause then cancel" : "cancel then pause"
            let job = try XCTUnwrap(store.loadEpisodeMapPreparationJobs().first { $0.itemId == itemId }, order)
            XCTAssertTrue(job.isCancelled, order)
            XCTAssertEqual(job.lastFailureCode, "cancelled", order)
            XCTAssertEqual(model.episodeMapPreparationStatus, "Cancelled", order)
            XCTAssertEqual(
                BackgroundPreparationPlanner.eligibleEpisodeJobs([job], episodePolicy: .off, hasLocalAudio: { _ in true }),
                [], "\(order): a cancelled job is never picked up again"
            )
        }
    }

    func testARunThatEndedWithoutRecordingIsNamedOnTheNextRequest() async throws {
        let fixture = try makeFixture()
        let model = fixture.model, store = fixture.store, itemId = fixture.itemId
        try store.saveEpisodeMapPreparationJob(EpisodeMapPreparationJob(
            id: "episode-map-job-\(itemId)", itemId: itemId, policy: .explicit, stage: .transcribe,
            lastFailureCode: EpisodeMapRunGuard.runningCode
        ))

        model.prepareEpisodeMap(itemId: itemId)
        XCTAssertEqual(
            model.diagnostics["episodeMapPreparationInterrupted:\(itemId)"],
            "previous_run_ended_unrecorded:stage=transcribe:unit=0"
        )
        await (try XCTUnwrap(model.episodeMapPreparationTask)).value
        XCTAssertEqual(try store.loadEpisodeMapPreparationJobs(), [])
    }

    // MARK: waiting for a download, and the one pending request

    func testWaitingForADownloadHoldsOnePendingRequestAndTellsObserversBeforeTheStatusChanges() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "p957-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = Gate1AppModel(
            audioPlaybackClient: NoopAudioPlaybackClient(),
            databaseURLOverride: root.appending(path: "library.sqlite")
        )
        let store = try model.libraryStoreForTesting()
        for id in ["p957-first", "p957-second"] {
            try store.saveItem(Item(
                id: id, title: id, mediaType: TargetType.transcriptBackedMedia.rawValue, text: nil,
                externalReference: nil, status: "ready",
                media: ItemMedia(sourceType: .remoteStream, durationMs: 10_000)
            ))
        }
        var statusSeenByObservers: [String] = []
        let observation = model.objectWillChange.sink { statusSeenByObservers.append(model.episodeMapPreparationStatus) }
        defer { observation.cancel() }

        XCTAssertEqual(model.episodeMapPreparationStatus, "Not started")
        XCTAssertNil(model.pendingMapGenerationItemId)
        model.prepareEpisodeMap(itemId: "p957-first")
        XCTAssertEqual(model.episodeMapPreparationStatus, "Waiting for download")
        XCTAssertEqual(model.pendingMapGenerationItemId, "p957-first")
        XCTAssertEqual(statusSeenByObservers.first, "Not started", "observers are told before the value changes, as @Published did")
        XCTAssertNil(model.episodeMapPreparationTask, "waiting for a download starts no run")

        model.prepareEpisodeMap(itemId: "p957-second")
        XCTAssertEqual(model.pendingMapGenerationItemId, "p957-second", "there is one pending slot, and the newest request takes it")

        model.pendingMapGenerationItemId = nil
        XCTAssertNil(model.pendingMapGenerationItemId)
    }

    /// #2509: a request that has to wait for its download writes its job row behind the tap, and the row lands with the
    /// stage a later run resumes from.
    func testAJobWaitingForItsDownloadIsSavedBehindTheTap() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "p2509-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = Gate1AppModel(
            audioPlaybackClient: NoopAudioPlaybackClient(),
            databaseURLOverride: root.appending(path: "library.sqlite")
        )
        let store = try model.libraryStoreForTesting()
        try store.saveItem(Item(
            id: "p2509-waiting", title: "p2509-waiting", mediaType: TargetType.transcriptBackedMedia.rawValue, text: nil,
            externalReference: nil, status: "ready",
            media: ItemMedia(sourceType: .remoteStream, durationMs: 10_000)
        ))

        model.prepareEpisodeMap(itemId: "p2509-waiting")

        XCTAssertEqual(model.episodeMapPreparationStatus, "Waiting for download")
        try await waitUntil("the waiting job is saved") {
            (try? store.loadEpisodeMapPreparationJobs())?.contains { $0.itemId == "p2509-waiting" } == true
        }
        let job = try XCTUnwrap(store.loadEpisodeMapPreparationJobs().first { $0.itemId == "p2509-waiting" })
        XCTAssertEqual(job.stage, .verifySource)
        XCTAssertEqual(job.policy, .explicit)
        XCTAssertNil(job.lastFailureCode)
        XCTAssertFalse(job.isCancelled)
        XCTAssertEqual(model.episodeMapPreparationStatus, "Waiting for download", "a saved job leaves the status alone")
    }

    /// #2509: the request's job save and a delete of the item's jobs share one queue, so deleting right after asking
    /// leaves no job behind.
    func testDeletingAWaitingItemsJobsRightAfterTheRequestLeavesNoJob() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "p2509-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = Gate1AppModel(
            audioPlaybackClient: NoopAudioPlaybackClient(),
            databaseURLOverride: root.appending(path: "library.sqlite")
        )
        let store = try model.libraryStoreForTesting()
        try store.saveItem(Item(
            id: "p2509-deleted", title: "p2509-deleted", mediaType: TargetType.transcriptBackedMedia.rawValue, text: nil,
            externalReference: nil, status: "ready",
            media: ItemMedia(sourceType: .remoteStream, durationMs: 10_000)
        ))

        model.prepareEpisodeMap(itemId: "p2509-deleted")
        model.deleteEpisodeMapPreparationJobsInBackground(itemId: "p2509-deleted")
        // Both calls took their places in line before they returned (#3331), so the ticket below waits behind both
        // writes, which share the queue. No clock: nothing here depends on when a Task first gets to run.
        try await StoreReader(store).readInOrder(AutomaticEpisodeMapJobs.orderKey) { _ in () }

        XCTAssertEqual(try store.loadEpisodeMapPreparationJobs(), [], "the delete ran after the request's save")
    }

    // MARK: clean-up files go off the main thread (#2510)

    private struct Leftovers {
        let chunks: URL
        let mapDirectory: URL
        let transient: URL
    }

    /// What a run leaves for the clean-up: exported audio chunks in Caches, a transient transcript folder in the map
    /// folder, and the ledger row that names it.
    private func seedLeftovers(_ fixture: Fixture) throws -> Leftovers {
        let caches = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let chunks = SourceTranscriptionCaches.directory(for: .chunks, itemId: fixture.itemId, cachesDirectory: caches)
        try FileManager.default.createDirectory(at: chunks, withIntermediateDirectories: true)
        try Data(count: 64).write(to: chunks.appending(path: "chunk-0.caf"))
        let mapDirectory = try fixture.model.episodeMapDirectory(itemId: fixture.itemId)
        let transient = mapDirectory.appending(path: "Transient", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: transient, withIntermediateDirectories: true)
        try Data(count: 8).write(to: transient.appending(path: "timeline.json"))
        try fixture.store.saveOwnedOfflineAsset(OwnedOfflineAsset(
            id: "episode-transcript-\(fixture.itemId)", itemId: fixture.itemId, category: .transientEpisodeTranscript,
            relativePath: "Transient/timeline.json", byteCount: 8, isReproducible: true
        ))
        return Leftovers(chunks: chunks, mapDirectory: mapDirectory, transient: transient)
    }

    func testTheAwaitedPurgeRemovesTheAudioChunksTheTransientFolderAndItsLedgerRow() async throws {
        let fixture = try makeFixture()
        let left = try seedLeftovers(fixture)
        let summaryBridge = left.mapDirectory.appending(path: "SummaryBridges/kept.caf")
        try FileManager.default.createDirectory(at: summaryBridge.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 8).write(to: summaryBridge)

        try await fixture.model.purgeTransientEpisodeTranscriptionCaches(itemId: fixture.itemId)

        XCTAssertFalse(FileManager.default.fileExists(atPath: left.chunks.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: left.transient.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: summaryBridge.path), "only the transient folder goes, not the finished map")
        XCTAssertEqual(try fixture.store.loadOwnedOfflineAssets().filter { $0.itemId == fixture.itemId }, [])
    }

    func testRemovingAnItemsMapArtifactsDeletesItsFilesInTheBackground() async throws {
        let fixture = try makeFixture()
        let left = try seedLeftovers(fixture)

        fixture.model.removeEpisodeMapArtifacts(itemId: fixture.itemId)

        XCTAssertEqual(try fixture.store.loadOwnedOfflineAssets().filter { $0.itemId == fixture.itemId }, [], "the ledger row goes at once")
        try await waitUntil("the map folder and the audio chunks to be removed") {
            !FileManager.default.fileExists(atPath: left.mapDirectory.path)
                && !FileManager.default.fileExists(atPath: left.chunks.path)
        }
    }

    func testTheExpiredJobCleanUpKeepsASavedMapAndRemovesOnlyItsTransientFolder() async throws {
        let fixture = try makeFixture()
        let left = try seedLeftovers(fixture)
        let kept = left.mapDirectory.appending(path: "SummaryBridges/kept.caf")
        try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(count: 8).write(to: kept)
        try fixture.store.saveEpisodeMapPreparationJob(EpisodeMapPreparationJob(
            id: "episode-map-job-\(fixture.itemId)", itemId: fixture.itemId, policy: .whileCharging,
            requestedAt: Date().addingTimeInterval(-8 * 24 * 60 * 60)
        ))
        try fixture.store.saveEditionFingerprintSpine(EditionFingerprintSpineArtifact(
            id: "spine-\(fixture.itemId)", itemId: fixture.itemId, landmarks: []
        ))

        fixture.model.purgeExpiredEpisodeMapPreparationJobs(store: fixture.store)

        try await waitUntil("the expired job to be deleted") { (try? fixture.store.loadEpisodeMapPreparationJobs())?.isEmpty == true }
        try await waitUntil("the transient folder and the audio chunks to be removed") {
            !FileManager.default.fileExists(atPath: left.transient.path)
                && !FileManager.default.fileExists(atPath: left.chunks.path)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path), "a saved map keeps its folder")
    }
}

@MainActor
private final class DeviceBox {
    var conditions = SpeechEngineConditions()
}

private final class StageBox {
    var stage: EpisodeMapPreparationStage?
}

private actor CallCounter {
    private var count = 0
    func next() -> Int {
        count += 1
        return count
    }
    var value: Int { count }
}

private final class ScriptedEpisodeTranscriber: SourceTranscriptionClient, @unchecked Sendable {
    var timeline = TranscriptTimeline(
        segments: [
            .init(id: "seg-1", startMs: 0, endMs: 12_000, text: "Distributed episode maps keep spoken margins aligned across dynamic editions"),
            .init(id: "seg-2", startMs: 12_000, endMs: 30_000, text: "Listeners hear a private summary bridge between the scenes of a long conversation")
        ],
        chapters: [],
        durationMs: 30_000
    )
    var onCall: (@MainActor () -> Void)?
    private let hangFirstCall: Bool
    private let counter = CallCounter()

    init(hangFirstCall: Bool) {
        self.hangFirstCall = hangFirstCall
    }

    func callCount() async -> Int {
        await counter.value
    }

    func transcribeSourceAudio(url: URL, itemId: String, durationMs: Int?, for purpose: HeldTranscription) async throws -> TranscriptTimeline {
        let call = await counter.next()
        if let onCall { await onCall() }
        if hangFirstCall, call == 1 {
            // Stands in for a long transcription: it ends only when the run is cancelled.
            try await Task.sleep(for: .seconds(600))
        }
        return timeline
    }
}

/// An available model that answers every chapter with the same grounded sentence and its own title, which a chapter run
/// must discard. It implements only the scene method, so the protocol's chapter default is what runs.
private struct ChapterSentenceModel: LocalFoundationModelClient {
    static let sentence = "How a small town keeps its library open."
    func availability() -> LocalFoundationModelAvailability { .available }
    func summarizeInterjections(context: String) async throws -> String { "" }
    func labelListeningMapChapter(text: String, chapterNumber: Int) async throws -> LocalListeningMapLabel {
        LocalListeningMapLabel(title: "A model title", description: Self.sentence, eligibility: .unknown)
    }
    func summarizeListeningMap(labels: [LocalListeningMapLabel]) async throws -> String { "" }
}

/// Answers the first chapter, then is busy for every later call: a fault of the moment, not a verdict on the text.
private final class BusyAfterFirstChapterModel: LocalFoundationModelClient, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    func availability() -> LocalFoundationModelAvailability { .available }
    func summarizeInterjections(context: String) async throws -> String { "" }
    func labelListeningMapChapter(text: String, chapterNumber: Int) async throws -> LocalListeningMapLabel {
        let call = lock.withLock { calls += 1; return calls }
        guard call == 1 else { throw LocalFoundationModelError.unavailable("busy") }
        return LocalListeningMapLabel(title: "A model title", description: ChapterSentenceModel.sentence, eligibility: .eligible)
    }
    func summarizeListeningMap(labels: [LocalListeningMapLabel]) async throws -> String { "" }
}

private struct UnavailableFoundationModel: LocalFoundationModelClient {
    func availability() -> LocalFoundationModelAvailability { .unavailable("test") }
    func summarizeInterjections(context: String) async throws -> String { throw LocalFoundationModelError.unavailable("test") }
    func labelListeningMapChapter(text: String, chapterNumber: Int) async throws -> LocalListeningMapLabel {
        throw LocalFoundationModelError.unavailable("test")
    }
    func summarizeListeningMap(labels: [LocalListeningMapLabel]) async throws -> String {
        throw LocalFoundationModelError.unavailable("test")
    }
}

/// #2082: the phone's name check follows the scene's language, so a German summary's role nouns are not refused.
final class ListeningMapSummaryLanguageTests: XCTestCase {
    private let german = """
    Der Gast erklärt, warum die Stadt in diesem Jahr so viele neue Wohnungen baut. \
    Der Sprecher findet, dass die neuen Regeln für den Wohnungsbau sehr geholfen haben.
    """

    func testTheSceneLanguageIsRecognisedForGermanAndEnglish() {
        XCTAssertEqual(ListeningMapSummaryValidator.transcriptLanguage(of: german), "de")
        XCTAssertEqual(ListeningMapSummaryValidator.transcriptLanguage(of: "The mayor explains why the city is building so many new homes this year."), "en")
    }

    func testAGermanSceneKeepsASummaryWithARoleNounItNeverSays() throws {
        let label = LocalListeningMapLabel(
            title: "Neue Wohnungen", description: "Der Moderator lobt den Wohnungsbau der Stadt.",
            eligibility: .eligible)
        XCTAssertNoThrow(try ListeningMapSummaryValidator.validate(label, sourceText: german))
    }
}
