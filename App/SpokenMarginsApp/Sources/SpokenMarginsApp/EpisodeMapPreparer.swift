import Foundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence
#if canImport(AVFoundation)
import AVFoundation
#endif

/// What the preparer asks of the model that owns it (#957). The preparer holds its host weakly; a run promotes it
/// once and holds it to the end, so a run in flight keeps the model alive exactly as it did when the model owned the task.
@MainActor
protocol EpisodeMapPreparerHost: AnyObject {
    var store: SQLiteSessionStore? { get }
    /// Read live at each use: tests and the model replace these services.
    var sourceTranscriptionClient: SourceTranscriptionClient { get }
    var localFoundationModelClient: any LocalFoundationModelClient { get }
    var podcastDownloadCoordinator: PodcastDownloadCoordinator? { get }

    func requireStore() throws -> SQLiteSessionStore
    func applicationSupportDirectory() throws -> URL
    func episodeMapDirectory(itemId: String) throws -> URL
    func requireOfflineLedger(store: SQLiteSessionStore, rootDirectory: @autoclosure () throws -> URL) rethrows -> OfflineStorageLedger
    func safePodcastEvidenceComponent(_ value: String) -> String
    func purgeSourceTranscriptionAudioCaches(itemId: String) async throws
    func purgeTransientEpisodeTranscriptionCaches(itemId: String) async throws
    /// The summary bridge audio for one scene. It is shared with package import and imported-podcast placement.
    func prepareSummaryBridgeAsset(
        itemId: String,
        proposalId: String,
        scene: PortableListeningMapScene,
        store: SQLiteSessionStore
    ) async throws -> OwnedOfflineAsset?

    /// The status is about to change. The model publishes it to its observers, as its `@Published` copy did.
    func episodeMapPreparationStatusWillChange()
    func recordEpisodeMapDiagnostic(_ key: String, _ value: String)
    /// Heat and Low Power Mode, read before a run and every `heatCheckInterval` while it works (#2092).
    func episodeMapDeviceConditions() -> SpeechEngineConditions

    func episodeMapWarn(_ message: String)
    func episodeMapSucceeded(_ message: String)
    /// Preparation could not start (no store, not a native audio item, a failed save).
    func episodeMapFailedToStart(_ error: Error)
    /// A run finished: when the item is the one on screen, refresh it, then Skim availability, then confirm.
    func episodeMapPreparationDidComplete(itemId: String, status: String)
    /// A run failed: when the item is the one on screen, report it.
    func episodeMapPreparationDidFail(itemId: String, error: Error)
}

/// Private episode map preparation (#957): the task, the item it runs for, the status and the one pending
/// request, moved out of the central model. The stages, the order they are saved in, every id, path and string
/// are the ones the model saved before the move; the pure steps are `EpisodeMapAssembly`.
///
/// Cancellation is cooperative: checks sit where they sat, a cancelled run records `isCancelled` and the next
/// request starts a new job at landmark zero. A pause (heat, Low Power Mode, iOS ending background time) cancels
/// the task the same way but keeps the job, so the background pass resumes it at its saved stage (#2092).
@MainActor
final class EpisodeMapPreparer {
    /// What the item screen shows. Every assignment tells the host first, as `@Published` did.
    private(set) var status = "Not started" {
        willSet { host?.episodeMapPreparationStatusWillChange() }
    }
    /// Chapter summaries (#2060): where each item's chapter run stands, for the item screen's Chapters card. Kept for an
    /// item with publisher chapters that ran or tried to run in this launch; every change tells the host first.
    private(set) var chapterProgress: [String: EpisodeMapProgress] = [:] {
        willSet { host?.episodeMapPreparationStatusWillChange() }
    }
    private(set) var task: Task<Void, Never>?
    private(set) var itemId: String?
    /// The one item whose map was asked for and is waiting on something else: its download, or a transcript
    /// the model is making. The model sets and clears it through `pendingMapGenerationItemId`.
    var pendingRequestItemId: String?
    /// The status while a held map waits for the listener's Speech Recognition answer (#4715).
    static let waitingForSpeechStatus = "Waiting for speech recognition"
    /// How often a run reads the phone's heat while it works. Tests shorten it.
    var heatCheckInterval: Duration = .seconds(10)
    /// Why the running task was cancelled, when it was a pause rather than the listener (#2092).
    private var stopReason: EpisodeMapRunStop?
    private var heatWatch: Task<Void, Never>?
    /// Held maps Allow retried while another map ran: each starts when the one before it ends (#4715).
    private var heldRetryStarts = OneAtATimeStarts<HeldMapRetry>()

    private struct HeldMapRetry {
        let itemId: String
        let policy: PreparationJobPolicy
        let trigger: EpisodeMapPreparationTrigger
    }

    private weak var host: (any EpisodeMapPreparerHost)?

    init(host: any EpisodeMapPreparerHost) {
        self.host = host
    }

    /// Cancels the running preparation when it is for `itemId`. The listener's stop always wins over a pause that
    /// is still unwinding, so the run ends with the job cancelled and a removed map is not brought back (#2092).
    func cancel(itemId: String) {
        if self.itemId == itemId {
            stopReason = .cancelled
            task?.cancel()
        }
    }

    /// Forgets a stopped chapter run's reason once the listener leaves the item (#2060). A run in flight is kept.
    func clearChapterStop(itemId: String) {
        guard let progress = chapterProgress[itemId], !progress.isWorking else { return }
        // A stop that hides the button for this item stays for the launch, so the next visit doesn't offer it again.
        if case .stopped(let stop) = progress.stage, ChapterSummaryButtonState.hidesButton(stop) { return }
        chapterProgress[itemId] = nil
    }

    private func setChapterProgress(_ itemId: String, _ stage: EpisodeMapProgress.Stage) {
        var progress = chapterProgress[itemId] ?? EpisodeMapProgress(itemId: itemId, stage: stage)
        progress.stage = stage
        chapterProgress[itemId] = progress
    }

    /// Stops the running preparation but keeps its job for a later pass (#2092). A run that was already cancelled,
    /// by the listener or an earlier pause, is left as it is.
    func pause(_ reason: EpisodeMapRunStop) {
        guard let task, !task.isCancelled, reason.keepsJob else { return }
        stopReason = stopReason ?? reason
        task.cancel()
    }

    /// Starts preparing the private map for `itemId`, or waits for its download. While another map runs, the listener's
    /// own request is refused with a warning; a held retry (`isHeldRetry`) waits quietly and starts when that map ends.
    func prepare(
        itemId requestedItemId: String,
        policy: PreparationJobPolicy = .explicit,
        trigger: EpisodeMapPreparationTrigger = .listenerRequest,
        isHeldRetry: Bool = false
    ) {
        guard let host else { return }
        // Chapter summaries (#2060): an episode with publisher chapters reports to its Chapters card, not with banners.
        let isChapterRun = !ChapterFollowingMap.publisherChapters(
            (try? host.store?.loadTranscriptTimelineChapters(itemId: requestedItemId)) ?? []).isEmpty
        // A tap while this item's own run is going (a double tap, or the While Charging pass) is the same run (#2060).
        if isChapterRun, task != nil, itemId == requestedItemId, !isHeldRetry { return }
        let retry = HeldMapRetry(itemId: requestedItemId, policy: policy, trigger: trigger)
        switch heldRetryStarts.offer(retry, key: requestedItemId, isHeldRetry: isHeldRetry, busy: task != nil) {
        case .start: break
        case .waitsItsTurn: return
        case .refuseBusy:
            if isChapterRun {
                // A background pass that finds the preparer busy shows nothing (#2060).
                if policy == .explicit { setChapterProgress(requestedItemId, .stopped(.busy)) }
            } else {
                host.episodeMapWarn("An episode map is already being prepared.")
            }
            return
        }
        do {
            let store = try host.requireStore()
            // A summary carries the id, media and external reference the run reads; the article text stays on disk (#2507).
            guard let item = try store.loadItemSummary(id: requestedItemId) else {
                throw SessionKitError.missingFixture("item:\(requestedItemId)") // what `loadItem` threw for a missing item
            }
            guard item.media?.sourceType == .nativeMediaFile || item.media?.sourceType == .remoteStream else {
                throw SessionKitError.invalidCommandForState("episode_map_requires_native_audio")
            }
            let existingJob = (try store.loadEpisodeMapPreparationJobs(itemId: requestedItemId)).first { !$0.isCancelled }
            if let interrupted = EpisodeMapRunGuard.interruptedRunDiagnostic(previous: existingJob) {
                host.recordEpisodeMapDiagnostic("episodeMapPreparationInterrupted:\(requestedItemId)", interrupted)
            }
            var job = existingJob ?? EpisodeMapPreparationJob(
                id: "episode-map-job-\(host.safePodcastEvidenceComponent(requestedItemId))",
                itemId: requestedItemId,
                policy: policy
            )
            job.policy = policy
            if existingJob == nil {
                job.stage = .verifySource
                job.nextUnitIndex = 0
            }
            job.lastFailureCode = nil
            // Saved behind the tap (#2509). Queued before a run's own first save, so that one lands after it.
            saveJobBehindTheTap(job, store: store)

            guard let localURL = host.podcastDownloadCoordinator?.validatedLocalURL(for: requestedItemId)
                ?? item.media?.url.flatMap(URL.init(string:)).flatMap({ $0.isFileURL ? $0 : nil }) else {
                if isChapterRun, !ChapterSummaryDownload.canDownload(mediaURL: item.media?.url) {
                    setChapterProgress(requestedItemId, .stopped(.cannotDownload))
                    return
                }
                if isChapterRun { setChapterProgress(requestedItemId, .downloading) }
                pendingRequestItemId = requestedItemId
                status = "Waiting for download"
                host.recordEpisodeMapDiagnostic(
                    "episodeMapPreparation:\(requestedItemId)",
                    EpisodeMapRunGuard.waitingDiagnostic(trigger: trigger, at: Date())
                )
                if host.podcastDownloadCoordinator?.downloadNow(itemId: requestedItemId) != true,
                   let remote = item.media?.url.flatMap(URL.init(string:)) {
                    host.podcastDownloadCoordinator?.register(
                        itemId: requestedItemId,
                        remoteURL: remote,
                        userInitiated: policy == .explicit
                    )
                }
                if policy == .explicit, !isChapterRun {
                    host.episodeMapSucceeded("Downloading the episode. Its private Listening Map will continue automatically.")
                }
                return
            }
            run(item: item, localURL: localURL, job: job, trigger: trigger, isChapterRun: isChapterRun)
        } catch {
            status = "Failed"
            if isChapterRun {
                if policy == .explicit { setChapterProgress(requestedItemId, .stopped(.other)) } else { chapterProgress[requestedItemId] = nil }
            } else {
                host.episodeMapFailedToStart(error)
            }
        }
    }

    private func run(
        item: LibraryItemSummary,
        localURL: URL,
        job initialJob: EpisodeMapPreparationJob,
        trigger: EpisodeMapPreparationTrigger,
        isChapterRun: Bool
    ) {
        guard let host else { return }
        if isChapterRun { setChapterProgress(item.id, .transcribing) }
        status = "Preparing"
        host.recordEpisodeMapDiagnostic(
            "episodeMapPreparation:\(item.id)",
            EpisodeMapRunGuard.startedDiagnostic(
                trigger: trigger,
                job: initialJob,
                thermal: host.episodeMapDeviceConditions().thermal,
                at: Date()
            )
        )
        itemId = item.id
        stopReason = nil
        // The task holds the preparer weakly, then the model strongly for the whole run, as it did when the model
        // owned the task. It is not cancelled when the model goes away.
        task = Task { [weak self] in
            guard let self, let host = self.host else { return }
            var job = initialJob
            defer {
                self.heatWatch?.cancel()
                self.heatWatch = nil
                self.stopReason = nil
                self.task = nil
                self.itemId = nil
                self.startNextHeldRetry()
            }
            do {
                let store = try host.requireStore()
                job.stage = .generateFingerprintSpine
                // Saved while the run is in flight, so a run iOS kills is named on the next request.
                job.lastFailureCode = EpisodeMapRunGuard.runningCode
                try await self.saveJob(job, store: store)
                let mapDirectory = try host.episodeMapDirectory(itemId: item.id)
                try FileManager.default.createDirectory(at: mapDirectory, withIntermediateDirectories: true)
                let digest = try await Task.detached(priority: .utility) {
                    try PodcastAnchorEvidenceGenerator.exactEditionSHA256(of: localURL)
                }.value
                try Task.checkCancellation()
                // The downloaded file's own length first; the stored one can be the feed's provisional length (#4186).
                var fileDurationMs: Int?
                if let duration = try? await AVURLAsset(url: localURL).load(.duration) {
                    let seconds = CMTimeGetSeconds(duration)
                    if seconds.isFinite, seconds > 0 { fileDurationMs = Int((seconds * 1_000).rounded()) }
                }
                let durationMs = EpisodeMapDuration.choose(fileMs: fileDurationMs, storedMs: item.media?.durationMs)
                let resumed = EpisodeMapAssembly.resumeFingerprints(
                    safeItemComponent: host.safePodcastEvidenceComponent(item.id),
                    nextUnitIndex: job.nextUnitIndex,
                    durationMs: durationMs,
                    minimumEvidenceDurationMs: PodcastAnchorEvidenceGenerator.minimumEvidenceDurationMs,
                    signatureExists: { assetID in
                        FileManager.default.fileExists(
                            atPath: mapDirectory.appending(path: "\(assetID).shazamsignature").path
                        )
                    }
                )
                var generatedLandmarks = resumed.landmarks
                var gridIndex = resumed.gridIndex
                var startMs = resumed.startMs
                job.nextUnitIndex = resumed.nextUnitIndex
                while startMs + PodcastAnchorEvidenceGenerator.minimumEvidenceDurationMs <= durationMs {
                    try Task.checkCancellation()
                    let assetID = EpisodeMapAssembly.signatureAssetId(
                        safeItemComponent: host.safePodcastEvidenceComponent(item.id),
                        gridIndex: gridIndex
                    )
                    let ledger = try host.requireOfflineLedger(store: store, rootDirectory: try host.applicationSupportDirectory())
                    let reservation = try await ledger.reserve(
                        ownerId: "episode-fingerprint-\(item.id)-\(gridIndex)",
                        byteCount: 2 * 1_024 * 1_024
                    )
                    let generated: GeneratedPodcastAnchorEvidence
                    do {
                        generated = try await PodcastAnchorEvidenceGenerator.generateLandmark(
                            sourceURL: localURL,
                            sourceStartMs: startMs,
                            outputDirectory: mapDirectory,
                            id: assetID
                        )
                    } catch {
                        try? await ledger.release(reservationId: reservation.id)
                        throw error
                    }
                    generatedLandmarks.append(EpisodeMapAssembly.downloadedLandmark(
                        safeItemComponent: host.safePodcastEvidenceComponent(item.id),
                        gridIndex: gridIndex,
                        startMs: startMs,
                        durationMs: generated.durationMs
                    ))
                    let generatedFileURL = generated.fileURL
                    let generatedByteCount = try await Gate1AppModel.offMain {
                        Int64((try? Data(contentsOf: generatedFileURL).count) ?? 0)
                    }
                    // Only while the item still has a row (#4227): a permanent delete asked during the render leaves no row or file.
                    guard try await ledger.commitIfItemExists(reservationId: reservation.id, asset: OwnedOfflineAsset(
                        id: assetID,
                        itemId: item.id,
                        category: .fingerprintMap,
                        relativePath: "SpokenMargins/EpisodeMaps/\(host.safePodcastEvidenceComponent(item.id))/\(assetID).shazamsignature",
                        byteCount: generatedByteCount,
                        isReproducible: true,
                        protections: [.activeEpisodeMapPreparation]
                    )) else { throw CancellationError() }
                    gridIndex += 1
                    startMs += SparseFingerprintSchedule.periodicIntervalMs
                    job.nextUnitIndex = gridIndex
                    try await self.saveJob(job, store: store)
                    if job.policy == .whileCharging {
                        job.lastFailureCode = nil
                        try await self.saveJob(job, store: store)
                        self.status = "Fingerprinting paused at landmark \(gridIndex)"
                        // A While Charging pass yields here; nothing is under way until the next pass (#2060).
                        if isChapterRun { self.chapterProgress[item.id] = nil }
                        host.recordEpisodeMapDiagnostic(
                            "episodeMapPreparation:\(item.id)",
                            EpisodeMapRunGuard.checkpointDiagnostic(landmark: gridIndex, at: Date())
                        )
                        return
                    }
                }

                job.stage = .transcribe
                try await self.saveJob(job, store: store)
                self.status = "Transcribing on device"
                let supportDirectory = try host.applicationSupportDirectory()
                var timeline: TranscriptTimeline
                let cachedTimeline: TranscriptTimeline? = if let relativePath = job.transientTranscriptRelativePath {
                    try await Gate1AppModel.offMain {
                        guard let cached = try? Data(contentsOf: supportDirectory.appending(path: relativePath)) else { return nil }
                        return try? JSONDecoder().decode(TranscriptTimeline.self, from: cached)
                    }
                } else {
                    nil
                }
                if let decoded = cachedTimeline {
                    timeline = decoded
                } else {
                    timeline = try await host.sourceTranscriptionClient.transcribeSourceAudio(
                        url: localURL,
                        itemId: item.id,
                        durationMs: durationMs,
                        for: initialJob.policy == .explicit ? .listenerEpisodeMap : .episodeMap
                    )
                    let transcriptData = try JSONEncoder().encode(timeline)
                    let safeItemID = host.safePodcastEvidenceComponent(item.id)
                    let relativePath = "SpokenMargins/EpisodeMaps/\(safeItemID)/Transient/timeline.json"
                    let transcriptURL = supportDirectory.appending(path: relativePath)
                    try FileManager.default.createDirectory(at: transcriptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let ledger = host.requireOfflineLedger(store: store, rootDirectory: supportDirectory)
                    let reservation = try await ledger.reserve(
                        ownerId: "episode-transcript-\(item.id)",
                        byteCount: Int64(transcriptData.count)
                    )
                    do {
                        try await Gate1AppModel.offMain { try transcriptData.write(to: transcriptURL, options: .atomic) }
                        guard try await ledger.commitIfItemExists(reservationId: reservation.id, asset: OwnedOfflineAsset(
                            id: "episode-transcript-\(safeItemID)",
                            itemId: item.id,
                            category: .transientEpisodeTranscript,
                            relativePath: relativePath,
                            byteCount: Int64(transcriptData.count),
                            isReproducible: true,
                            protections: [.activeEpisodeMapPreparation]
                        )) else { throw CancellationError() }
                    } catch {
                        try? await ledger.release(reservationId: reservation.id)
                        try? await Gate1AppModel.offMain { try FileManager.default.removeItem(at: transcriptURL) }
                        throw error
                    }
                    job.transientTranscriptRelativePath = relativePath
                    try await self.saveJob(job, store: store)
                }
                try await host.purgeSourceTranscriptionAudioCaches(itemId: item.id)
                let itemID = item.id
                let savedTimeline = try await Gate1AppModel.offMain { try store.loadTranscriptTimeline(itemId: itemID) }
                if let publisherChapters = savedTimeline?.timeline.chapters,
                   !publisherChapters.isEmpty {
                    timeline.chapters = publisherChapters
                }

                job.stage = .generatePhraseSketch
                try await self.saveJob(job, store: store)
                let sketch = TranscriptPhraseSketchBuilder.makeArtifact(
                    id: "episode-sketch-\(host.safePodcastEvidenceComponent(item.id))",
                    itemId: item.id,
                    timeline: timeline
                )

                let savedSpine = try await Gate1AppModel.offMain { try store.loadEditionFingerprintSpine(itemId: itemID) }
                let allLandmarks = EpisodeMapAssembly.mergedLandmarks(
                    existing: savedSpine?.landmarks ?? [],
                    generated: generatedLandmarks,
                    sketchWindows: sketch.windows
                )
                let spine = EditionFingerprintSpineArtifact(
                    id: "episode-spine-\(host.safePodcastEvidenceComponent(item.id))",
                    itemId: item.id,
                    canonicalURL: item.externalReference ?? item.media?.url,
                    producingEditionDurationMs: durationMs,
                    producingEditionSHA256: digest,
                    landmarks: allLandmarks
                )

                job.stage = .segmentScenes
                try await self.saveJob(job, store: store)
                let drafts = EpisodeSceneSegmenter.makeDrafts(timeline: timeline)
                // Chapter mode (#2060): one scene per publisher chapter, the publisher's title, and only a sentence from the model.
                let chapterMode = EpisodeSceneSegmenter.isChapterMode(timeline: timeline)
                var scenes: [PortableListeningMapScene] = []
                var chapterWordCounts: [Int] = []
                var languageRefused = false
                var undecided = false
                job.stage = .generateSummaries
                try await self.saveJob(job, store: store)
                if chapterMode {
                    self.chapterProgress[item.id] = EpisodeMapProgress(
                        itemId: item.id, stage: .writing, decided: 0, total: drafts.count)
                }
                for draft in drafts {
                    try Task.checkCancellation()
                    let text = EpisodeMapAssembly.sceneText(for: draft, in: timeline)
                    // The step an article's scenes share (#3450).
                    let labeler = SceneSummaryLabeler(client: host.localFoundationModelClient)
                    guard chapterMode else {
                        let label = await labeler.label(text: text, chapterNumber: draft.order + 1)
                        scenes.append(EpisodeMapAssembly.scene(draft: draft, label: label, landmarks: allLandmarks))
                        continue
                    }
                    let words = ChapterSummaryText.wordCount(text)
                    chapterWordCounts.append(words)
                    var label: ListeningMapSummaryValidator.SceneLabel?
                    // Why a chapter has no sentence, saved on its scene so the card is right after a relaunch.
                    var blankReason: String?
                    if words < ChapterSummaryButtonState.minimumChapterWords {
                        // A chapter with too little speech (a sponsor read) keeps its title with no sentence.
                        blankReason = ChapterFollowingMap.tooLittleSpeechReason
                    } else {
                        let detailed = await labeler.detailedAnswer(
                            text: text, chapterNumber: draft.order + 1,
                            mode: .chapter(publisherTitle: draft.publisherTitle ?? ""))
                        switch detailed.answer {
                        case .label(let accepted): label = accepted
                        case .rejected: break // the model's answer was checked and refused: decided, with no sentence
                        case .modelFailed:
                            // Busy or not ready on both tries: the chapter is still undecided, so the run ends Try again.
                            blankReason = ChapterFollowingMap.modelFailedReason
                            undecided = true
                        }
                        if detailed.unsupportedLanguage {
                            blankReason = ChapterFollowingMap.unsupportedLanguageReason
                            languageRefused = true
                        }
                    }
                    let scene = EpisodeMapAssembly.scene(
                        draft: draft, label: label, landmarks: allLandmarks, chapterMode: true, blankReason: blankReason)
                    scenes.append(scene)
                    if var progress = self.chapterProgress[item.id] {
                        progress.decided += 1
                        if scene.eligibility == .eligible, let summary = scene.summaryText, !summary.isEmpty {
                            progress.summaries[ChapterSummaryText.chapterId(ofSceneId: draft.id)] = summary
                        }
                        self.chapterProgress[item.id] = progress
                    }
                }
                let proposal = PortableListeningMapProposalArtifact(
                    id: "episode-map-proposal-\(host.safePodcastEvidenceComponent(item.id))",
                    createdAt: Date(),
                    generator: EpisodeMapAssembly.proposalGenerator(
                        foundationModelAvailable: host.localFoundationModelClient.availability().isAvailable
                    ),
                    scenes: scenes
                )

                job.stage = .renderBridges
                try await self.saveJob(job, store: store)
                for scene in scenes where scene.eligibility == .eligible && scene.summaryText?.isEmpty == false {
                    try Task.checkCancellation()
                    _ = try await host.prepareSummaryBridgeAsset(
                        itemId: item.id,
                        proposalId: proposal.id,
                        scene: scene,
                        store: store
                    )
                }

                job.stage = .commit
                // One background step, so a cancel can't land between the saves and leave half a map.
                let commitJob = job
                let projection = EpisodeFingerprintAlignment.makeProjection(
                    id: "episode-projection-\(host.safePodcastEvidenceComponent(item.id))",
                    itemId: item.id,
                    proposalId: proposal.id,
                    recipientEditionSHA256: digest,
                    matches: EpisodeMapAssembly.identityMatches(for: allLandmarks),
                    exactEdition: true
                )
                // One transaction that first checks the item still has a row (`commitEpisodeMapRun`): a permanent delete asked
                // while the run finished lands before the check (nothing is written; the run stops as cancelled) or after the
                // commit (the delete takes these rows with the item) (#4227).
                let committed = try await Gate1AppModel.offMain {
                    try store.commitEpisodeMapRun(
                        itemId: itemID, job: commitJob, spine: spine, sketch: sketch, proposal: proposal,
                        projection: projection)
                }
                guard committed else { throw CancellationError() }
                try await host.purgeTransientEpisodeTranscriptionCaches(itemId: item.id)
                try Task.checkCancellation() // the purge now suspends; a cancel that lands there must not complete the run
                job.stage = .completed
                let jobID = job.id
                try await Gate1AppModel.offMain { try store.deleteEpisodeMapPreparationJob(id: jobID) }
                self.status = EpisodeMapAssembly.completionStatus(scenes: scenes)
                if chapterMode {
                    let saved = scenes.contains { $0.eligibility == .eligible && $0.summaryText?.isEmpty == false }
                    // Done only when every chapter is decided; a chapter the model never answered keeps the retry.
                    let done = saved && !undecided
                    let reason: EpisodeMapProgress.StopReason = undecided
                        ? .other
                        : languageRefused
                            ? .language
                            : EpisodeMapProgress.reasonForNoSummaries(
                                chapterWordCounts: chapterWordCounts, minimumWords: ChapterSummaryButtonState.minimumChapterWords)
                    if done || initialJob.policy == .explicit {
                        self.setChapterProgress(item.id, done ? .done : .stopped(reason))
                    } else {
                        self.chapterProgress[item.id] = nil // a background pass that saved nothing shows nothing
                    }
                } else if isChapterRun {
                    self.chapterProgress[item.id] = nil
                }
                host.recordEpisodeMapDiagnostic("episodeMapPreparation:\(item.id)", EpisodeMapAssembly.completionDiagnostic(
                    landmarkCount: allLandmarks.count,
                    sceneCount: scenes.count
                ))
                host.episodeMapPreparationDidComplete(itemId: item.id, status: self.status)
            } catch where self.stopReason != nil || error is CancellationError {
                // A pause can surface as the transcriber's own error rather than CancellationError.
                let stop = self.stopReason ?? .cancelled
                let diagnostic = EpisodeMapRunGuard.stop(stop, job: &job, at: Date())
                try? await self.saveJob(job, store: host.store)
                if stop.keepsJob {
                    // The saved transcript stays, so the next pass skips transcription; only scratch audio goes.
                    try? await host.purgeSourceTranscriptionAudioCaches(itemId: item.id)
                } else {
                    try? await host.purgeTransientEpisodeTranscriptionCaches(itemId: item.id)
                }
                self.status = EpisodeMapRunGuard.pausedStatus(stop)
                if isChapterRun {
                    // Heat on a run the listener asked for shows Paused; a background pass's pause and a cancel show nothing.
                    if case .heat = stop, initialJob.policy == .explicit {
                        self.setChapterProgress(item.id, .paused)
                    } else {
                        self.chapterProgress[item.id] = nil
                    }
                }
                host.recordEpisodeMapDiagnostic("episodeMapPreparation:\(item.id)", diagnostic)
            } catch {
                job.lastFailureCode = SafeErrorText.describe(error)
                let held = HeldTranscription.isHold(error)
                if held {
                    // #4715: the map waits for the listener's answer, with no failure banner, and starts again on Allow. The
                    // gate already owed the card for a map they asked for. One retry per item whichever purpose held it.
                    SpeechAskController.shared.transcriptionHeld(.episodeMap, key: item.id) { [weak self] in
                        MainThreadOperationLabels.shared.scoped("episodeMap.heldRetry") {
                            self?.prepare(itemId: item.id, policy: initialJob.policy, trigger: trigger, isHeldRetry: true)
                        }
                    }
                    // A decided no: the map can't be made, so the status stops saying it waits (no banner, as before).
                    SpeechAskController.shared.heldRetries.whenDeclined(.episodeMap, key: item.id) { [weak self] in
                        guard let self, self.task == nil, self.status == Self.waitingForSpeechStatus else { return }
                        self.status = "Failed"
                        if isChapterRun { self.setChapterProgress(item.id, .stopped(.speechPermission)) }
                    }
                }
                try? await self.saveJob(job, store: host.store)
                self.status = held ? Self.waitingForSpeechStatus : "Failed"
                if isChapterRun {
                    // Waiting on the Speech Recognition answer still reads Transcribing (Defaults taken 14). A background
                    // pass that fails shows nothing.
                    if held || initialJob.policy == .explicit {
                        self.setChapterProgress(item.id, held ? .transcribing : .stopped(.other))
                    } else {
                        self.chapterProgress[item.id] = nil
                    }
                }
                host.recordEpisodeMapDiagnostic(
                    "episodeMapPreparation:\(item.id)",
                    EpisodeMapRunGuard.failedDiagnostic(SafeErrorText.describe(error), stage: job.stage, at: Date())
                )
                // A chapter run's card says it stopped; it shows no failure banner (#2060).
                if !held, !isChapterRun { host.episodeMapPreparationDidFail(itemId: item.id, error: error) }
            }
        }
        watchHeat(policy: initialJob.policy)
    }

    /// The map that ran has ended: start the held retries that waited for it, one run at a time. One that waits for its
    /// download or fails to start leaves the preparer free, so the next one starts too.
    private func startNextHeldRetry() {
        while let next = heldRetryStarts.next(busy: task != nil) {
            prepare(itemId: next.itemId, policy: next.policy, trigger: next.trigger, isHeldRetry: true)
        }
    }

    /// Saves the job on a background thread. It is not tied to the run's cancellation: a cancelled run still records
    /// where it stopped, as the synchronous save did. Saves run in the order they were asked, in line with the
    /// automatic queueing's saves and the job deletes, so the request's save can't land after the run's first save
    /// and put the older stage back, or bring back a deleted job (#2509).
    private func saveJob(_ job: EpisodeMapPreparationJob, store: SQLiteSessionStore?) async throws {
        guard let task = enqueueSaveJob(job, store: store) else { return }
        try await task.value
    }

    /// Takes the save's place in line now and returns the task that runs it (#3331).
    private func enqueueSaveJob(_ job: EpisodeMapPreparationJob, store: SQLiteSessionStore?) -> Task<Void, Error>? {
        guard let store else { return nil }
        // Only while the item has a row, so a run that stops after a permanent delete can't write its job back (#4227).
        return StoreReader(store).enqueueInOrder(AutomaticEpisodeMapJobs.orderKey) { _ = try $0.saveEpisodeMapPreparationJobIfItemExists(job) }
    }

    /// The start of a request: the job row is written behind the tap, ahead of the run's own first save. A save that
    /// fails fails the start, as the synchronous save did, only when the request is still waiting for its download; a
    /// run that has started saves the job again and reports its own failure.
    private func saveJobBehindTheTap(_ job: EpisodeMapPreparationJob, store: SQLiteSessionStore) {
        let itemId = job.itemId
        // The place in line is taken here, in the order the calls were made; a `Task` that took it would race a delete
        // asked right after (#3331).
        let saved = enqueueSaveJob(job, store: store)
        Task { [weak self] in
            do {
                try await saved?.value
            } catch {
                guard let self, let host = self.host, self.task == nil, self.pendingRequestItemId == itemId else { return }
                self.status = "Failed"
                host.episodeMapFailedToStart(error)
            }
        }
    }

    /// Reads the phone's heat while the run works, and pauses it at serious heat (#2092). Before this, heat was
    /// read only when a run started, and a 60-minute episode kept transcribing for 21 minutes at serious heat.
    private func watchHeat(policy: PreparationJobPolicy) {
        heatWatch?.cancel()
        let interval = heatCheckInterval
        heatWatch = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.pauseIfDeviceAsks(policy: policy) == false else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// True when the run is gone or was just paused.
    private func pauseIfDeviceAsks(policy: PreparationJobPolicy) -> Bool {
        guard task != nil, let host else { return true }
        guard let reason = EpisodeMapRunGuard.yieldReason(conditions: host.episodeMapDeviceConditions(), policy: policy) else {
            return false
        }
        pause(reason)
        return true
    }
}
