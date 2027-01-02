import SessionKit
import SessionKitPersistence

extension Gate1AppModel {
    /// No transcription of this run exists yet at launch, so a Margin still "pending" lost its worker with the
    /// last run: settle it so it offers Retry instead of promising work (#942). The scan and the writes run off the
    /// main thread (#2509). A Margin this run saved as pending (a new recording, a Watch import) is left
    /// alone, whenever it was made; the screen is read again after, when any were settled.
    ///
    /// Then, once per install, the Listen Back thoughts stranded before #6409 are handed to transcription (#6410). That
    /// pass runs only after the settle succeeds, so a thought the last run left "pending" is already "failed" and is found;
    /// a settle that throws leaves the pass for the next launch.
    func settleOrphanedTranscriptions(store: SQLiteSessionStore) {
        Task.detached(priority: .utility) { [weak self] in
            let outcome = StrandedListenBackThought.settleThenTakeOnce(
                defaults: .standard,
                settle: { try store.settleOrphanedTranscriptions(skippingMarginsSavedThisRun: true) },
                read: { try store.strandedListenBackThoughts() }
            )
            switch outcome.settled {
            case .success(let settled): await self?.orphanedTranscriptionsSettled(settled)
            case .failure(let error): await self?.orphanedTranscriptionsSettled(failure: error)
            }
            switch outcome.stranded {
            case .success(let stranded): await self?.requeueStrandedListenBackThoughts(stranded)
            case .failure(let error): await self?.recordStrandedThoughtReadFailure(error)
            case nil: break
            }
        }
    }

    /// Each thought goes through the path a Retry tap uses (`retryWaitingTranscriptions`), which reads it again and skips
    /// one deleted since. A thought that fails again stays failed with Retry; the pass is already marked as run.
    private func requeueStrandedListenBackThoughts(_ stranded: [Interjection]) {
        guard !stranded.isEmpty else { return }
        diagnostics["strandedListenBackThoughtsRequeued"] = "\(stranded.count)"
        _ = retryWaitingTranscriptions(identities: stranded.map(Self.marginIdentity))
    }

    private func recordStrandedThoughtReadFailure(_ error: Error) {
        diagnostics["strandedListenBackThoughtsRequeued"] = "failed:\(SafeErrorText.describe(error))"
    }

    private func orphanedTranscriptionsSettled(_ count: Int) {
        guard count > 0 else { return }
        diagnostics["orphanedTranscriptionsSettled"] = "\(count)"
        refreshSelectedItemInBackground()
        refreshMarginRowsInBackground()
    }

    private func orphanedTranscriptionsSettled(failure: Error) {
        diagnostics["orphanedTranscriptionsSettled"] = "failed:\(SafeErrorText.describe(failure))"
    }

    /// A manual Retry failed. A Margin never transcribed would stay "pending" with the retry over; one that has
    /// words keeps them and its status (#942).
    /// `failure` is stored and read by the listener's wording; only `diagnostic` (`SafeErrorText`) goes in the export.
    func recordFailedRetry(of interjection: Interjection, failure: String, diagnostic: String) {
        diagnostics[Self.marginDiagnosticKey("interjectionTranscription", interjection)] = "retry_failed:\(diagnostic)"
        diagnostics["lastInterjectionTranscriptionFailure"] = "\(interjection.id):\(diagnostic)"
        run { engine in
            snapshot = try engine.transcriptionRetryFailed(interjectionId: interjection.id, sessionId: interjection.sessionId, error: failure)
            refreshSelectedItemInBackground()
            refreshMarginRow(sessionId: interjection.sessionId, interjectionId: interjection.id)
        }
    }

    /// Retry asks for a fresh transcription, so words the listener deleted may be replaced by it. Work that was
    /// already running when they deleted them is still dropped by the engine (#942).
    func scheduleRetriedTranscription(for interjection: Interjection) {
        engine?.transcriptionRequested(interjectionId: interjection.id, sessionId: interjection.sessionId)
        scheduleTranscription(for: interjection)
    }

    // MARK: Source transcript finishes (#2512)
    // The main-actor stretches that end a source-transcript import, labelled so a hang names them.

    func finishDiscoveredSourceTranscript(_ timeline: TranscriptTimeline, itemId: String, linkType: String) async {
        diagnostics["sourceTranscriptDiscovery:\(itemId)"] = "attached:\(DiagnosticsExport.mediaType(linkType))"
        await attachSourceTranscriptTimelineOffMain(timeline, itemId: itemId)
        if SourceTranscriptParsing.untimedPublishedText(timeline) != nil { lineUpArrivedUntimedTranscript(itemId: itemId) }
    }

    func markSourceTranscriptUnavailable(itemId: String, lastFailure: String) {
        SubstackTranscriptLookups.asked.remove(itemId) // the next open may try the download again (#6856)
        hangTelemetry.labels.scoped("sourceTranscriptUnavailable") {
            diagnostics["sourceTranscriptDiscovery:\(itemId)"] = "unavailable:\(lastFailure)"
            diagnostics["sourceTranscriptionStatus"] = "unavailable"
            if activeItemId == itemId {
                sourceTranscriptStatus = "unavailable"
                snapshot.sourceTranscriptStatus = "unavailable"
            }
        }
    }

    func finishFullSourceTranscription(_ timeline: TranscriptTimeline, itemId: String) async {
        // The slot stays taken while the transcript is saved off the main thread: until it is, the item has no transcript
        // id, and a Listening Map request or an item open would start a second transcription of the same audio.
        await attachSourceTranscriptTimelineOffMain(timeline, itemId: itemId)
        importedPodcastPlacement.releaseFullSourceTranscription(itemId: itemId)
    }

    func failFullSourceTranscription(itemId: String, error: Error) {
        hangTelemetry.labels.scoped("sourceTranscriptionFailed") {
            importedPodcastPlacement.releaseFullSourceTranscription(itemId: itemId)
            diagnostics["sourceTranscriptionStatus"] = "unavailable"
            diagnostics["sourceTranscriptionError"] = SafeErrorText.describe(error)
            if activeItemId == itemId {
                sourceTranscriptStatus = "unavailable"
                snapshot.sourceTranscriptStatus = "unavailable"
            }
            if pendingMapGenerationItemId == itemId {
                pendingMapGenerationItemId = nil
            }
            if activeItemId == itemId, lastError == nil {
                statusMessage = "Audio ready. Source transcript and Listening Map are unavailable; notes will use timestamp context."
            }
        }
    }
}
