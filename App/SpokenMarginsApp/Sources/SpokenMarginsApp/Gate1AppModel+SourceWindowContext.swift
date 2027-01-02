import Foundation
import Security
import SessionKit
import SessionKitAI
import SessionKitAudio
import SessionKitSharing
import SessionKitSupertonic
import SessionKitPersistence
import SessionKitFeeds
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(PDFKit)
import PDFKit
#endif

/// A Margin's source-window context and its voice transcription (#966).
extension Gate1AppModel {
    /// The tap hands over what was heard around a Margin: write it to temporary files, then transcribe if the
    /// Margin's own note transcription has finished (otherwise that completion schedules this). The files, up to two
    /// minutes of audio, are written and removed off the main thread (#2510).
    func handleHeardSourceWindow(_ window: HeardAudioWindow) async {
        let key = HeardAudioWindowRecorder.key(window.request)
        let diagnosticKey = Self.marginDiagnosticKey("heardSourceWindow", sessionId: window.request.sessionId, interjectionId: window.request.interjectionId)
        let root = heardSourceWindows.rootDirectory
        let ticket = heardSourceWindows.reserve(key)
        let written = await Task.detached(priority: .utility) {
            Result { try HeardSourceWindowFiles.write(window, in: root) }
        }.value
        let files: [HeardSourceWindowFiles.Segment]
        switch written {
        case .success(let segments): files = segments
        case .failure(let error):
            diagnostics[diagnosticKey] = "write_failed:\(SafeErrorText.describe(error))"
            return
        }
        // A newer hand-over for this Margin may have started while this one wrote; the newer window wins, in either order.
        guard heardSourceWindows.isLatest(ticket, for: key) else {
            HeardSourceWindowFiles.deleteInBackground(files)
            return
        }
        HeardSourceWindowFiles.deleteInBackground(heardSourceWindows.adopt(files, key: key))
        let totalMs = files.reduce(0) { $0 + $1.durationMs }
        diagnostics[diagnosticKey] = "captured:\(totalMs)ms;segments=\(files.count);before=\(window.coversBeforeAnchor ? 1 : 0);after=\(window.coversAfterAnchor ? 1 : 0);end=\(window.endReason)"
        // #652: drop the files when the Margin is gone or its context is already ready; if the Margins can't be read, keep
        // them for a later schedule. The read and the schedule run on the main thread; label them for the hang probe (#2512).
        hangTelemetry.labels.scoped("heardSourceWindow") {
            guard !files.isEmpty, let store, let margins = try? store.loadInterjections(sessionId: window.request.sessionId) else { return }
            let interjection = margins.first(where: { $0.id == window.request.interjectionId })
            guard let interjection, HeardSourceWindowFiles.isStillNeeded(by: interjection) else {
                heardSourceWindows.discardInBackground(key)
                return
            }
            scheduleSourceWindowContextIfNeeded(for: interjection)
        }
    }

    /// No heard audio yet: the tap delivers it about a minute after playback resumes. If it never arrives (the listener
    /// stopped, or the tap wasn't running), say so instead of leaving context pending forever.
    private func awaitHeardSourceWindow(for interjection: Interjection) {
        let key = Self.marginIdentity(interjection)
        diagnostics[Self.marginDiagnosticKey("sourceWindowTranscription", interjection)] = "waiting:heard_audio"
        // A mark keeps no heard audio (#6854): it stays pending for a transcript instead of giving up after four minutes.
        if interjection.isUnansweredMark { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(240))
            guard let self, self.heardSourceWindows.segments(for: key) == nil,
                  !self.pendingSourceContextInterjectionIds.contains(key),
                  let store = self.store,
                  let current = try? store.loadInterjections(sessionId: interjection.sessionId).first(where: { $0.id == interjection.id }),
                  current.anchorContextStatus != .ready else { return }
            self.markSourceWindowUnavailable(interjection, diagnostic: "failed:heard_audio_unavailable")
        }
    }

    /// The Margin's source context can't be recovered: its row says so, with no banner.
    private func markSourceWindowUnavailable(_ interjection: Interjection, diagnostic: String) {
        diagnostics[Self.marginDiagnosticKey("sourceWindowTranscription", interjection)] = diagnostic
        run { engine in
            snapshot = try engine.sourceWindowContextUnavailable(interjectionId: interjection.id, sessionId: interjection.sessionId)
            refreshSelectedItemInBackground()
            refreshMarginRow(sessionId: interjection.sessionId, interjectionId: interjection.id)
        }
    }

    /// #4715: a held source window waits for the answer with its heard audio kept. A decided no ends it: the audio goes and
    /// the Margin reads unavailable, unless a retry is already working on it.
    private func whenSourceWindowDeclined(_ interjection: Interjection, diagnostic: String) {
        let key = Self.marginIdentity(interjection)
        SpeechAskController.shared.heldRetries.whenDeclined(.sourceWindow, key: key) { [weak self] in
            guard let self, !self.pendingSourceContextInterjectionIds.contains(key) else { return }
            self.heardSourceWindows.discardInBackground(key)
            self.markSourceWindowUnavailable(interjection, diagnostic: diagnostic)
        }
    }

    private func transcribeHeardSourceWindow(for interjection: Interjection, itemId: String, reportsResult: Bool) {
        let key = Self.marginIdentity(interjection)
        guard !pendingSourceContextInterjectionIds.contains(key), let files = heardSourceWindows.take(key) else { return }
        pendingSourceContextInterjectionIds.insert(key)
        diagnostics[Self.marginDiagnosticKey("sourceWindowTranscription", interjection)] = "scheduled:heard_audio"
        diagnostics[Self.marginDiagnosticKey("sourceWindowContextProvenance", interjection)] = "heard_stream_audio"
        if reportsResult { reportConfirmation("Recovering source context…", answersRetryTap: true) }
        run { engine in
            snapshot = try engine.sourceWindowContextPending(interjectionId: interjection.id, sessionId: interjection.sessionId)
        }
        Task { [weak self] in
            guard let self else { return }
            var parts: [(startMediaTimeMs: Int, timeline: MediaTimeline)] = []
            var failure: String?
            var held = false
            for file in files {
                // A unique folder per segment: the transcriber reuses an existing export in the same folder.
                let scratchID = "heard-\(UUID().uuidString)"
                do {
                    let analysis = try await self.sourceTranscriptionClient.transcribeSourceAudioWindowWithEvidence(
                        url: file.url, itemId: scratchID, anchorMediaTimeMs: 0, durationMs: file.durationMs,
                        windowBeforeMs: 0, windowAfterMs: file.durationMs, for: .sourceWindow
                    )
                    parts.append((file.startMediaTimeMs, analysis.timeline))
                } catch {
                    failure = SafeErrorText.describe(error)
                    self.noteSourceWindowHeld(interjection, error: error)
                    held = held || HeldTranscription.isHold(error)
                }
                // The scratch folder holds a whole exported window; clear it off the main actor (#2510).
                _ = try? await Self.offMain {
                    if let caches = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
                        try? SourceTranscriptionCaches.remove(.windows, itemId: scratchID, cachesDirectory: caches)
                    }
                }
            }
            let timeline = HeardAudioWindow.episodeTimeline(parts)
            let outcome = SourceWindowTranscriptionOutcome(hasWords: !timeline.segments.isEmpty, held: held)
            await MainActor.run {
                // #4715: a held window goes back before the mark clears, so Allow's retry and the 240 s wait both find it.
                HeardSourceWindowFiles.deleteInBackground(self.heardSourceWindows.finishTranscription(of: files, key: key, outcome: outcome))
                self.pendingSourceContextInterjectionIds.remove(key)
                let transcriptionKey = Self.marginDiagnosticKey("sourceWindowTranscription", interjection)
                self.run { engine in
                    if outcome == .waitingForAnswer {
                        self.diagnostics[transcriptionKey] = "waiting:speech_recognition" // still pending; Allow retries it
                        self.whenSourceWindowDeclined(interjection, diagnostic: "failed:heard_audio:\(failure ?? "no_speech")")
                    } else if outcome == .unavailable {
                        self.snapshot = try engine.sourceWindowContextUnavailable(interjectionId: interjection.id, sessionId: interjection.sessionId)
                        self.diagnostics[transcriptionKey] = "failed:heard_audio:\(failure ?? "no_speech")"
                        if reportsResult { self.reportWarning("Source context could not be recovered from the audio you heard.", answersRetryTap: true) }
                    } else {
                        self.snapshot = try engine.sourceWindowContextCompleted(interjectionId: interjection.id, sessionId: interjection.sessionId, timeline: timeline)
                        self.diagnostics[transcriptionKey] = "complete:heard_audio:\(timeline.segments.count)_segments"
                    }
                    self.refreshSelectedItemInBackground()
                    self.refreshMarginRow(sessionId: interjection.sessionId, interjectionId: interjection.id)
                    // After the row refresh, so the banner reads the status the retry stored (#3856).
                    if reportsResult, outcome == .completed {
                        self.reportConfirmation(self.contextRetryResultMessage(sessionId: interjection.sessionId, interjectionId: interjection.id), answersRetryTap: true)
                    }
                }
            }
        }
    }

    @discardableResult
    func scheduleSourceWindowContextIfNeeded(for interjection: Interjection, reportsResult: Bool = false) -> Bool {
        // A written Margin, a reply, or a moved Margin with no place (#4233) gets no source context.
        guard interjection.canHaveSourceContext,
              let anchorMediaTimeMs = interjection.anchor.mediaTimeMs,
              let store,
              let item = try? store.loadItemSummary(id: interjection.itemId), // media and id only: not the item's text (#2506)
              let sourceURLString = item.media?.url,
              let canonicalSourceURL = URL(string: sourceURLString) else {
            return false
        }
        // Acoustic evidence can fail before note transcription starts; that fallback must not race the note for the speech service.
        let saved = try? store.loadInterjection(id: interjection.id, sessionId: interjection.sessionId) // one row, not every Margin of the session (#2506)
        guard saved?.transcriptionStatus != "pending",
              !pendingSourceContextInterjectionIds.contains(Self.marginIdentity(interjection)) else { return false }
        switch item.media?.sourceType {
        case .some(.nativeMediaFile), .some(.remoteStream):
            break
        default:
            return false
        }
        // A stored transcript answers it with no audio work. Cutting the window out decodes the whole timeline (several MB
        // for a podcast), so that read runs off the main actor (#2506). The stamp says whether there is a timeline
        // without decoding it; with none, the audio work starts here as before.
        if (try? store.transcriptTimelineStamp(itemId: item.id)) != nil {
            let identity = Self.marginIdentity(interjection)
            // Held while the read runs, so a retry sweep can't start a second schedule for the same Margin.
            pendingSourceContextInterjectionIds.insert(identity)
            Task { [weak self, itemId = item.id, beforeMs = sourceWindowContextBeforeMs, afterMs = sourceWindowContextAfterMs] in
                let window = try? await StoreReader(store).read {
                    try $0.storedSourceContextWindow(
                        itemId: itemId, anchorMediaTimeMs: anchorMediaTimeMs, windowBeforeMs: beforeMs, windowAfterMs: afterMs)
                }
                guard let self else { return }
                // The answer lands on the main actor after the read; label it for the hang probe (#2255).
                self.hangTelemetry.labels.scoped("sourceWindowStoredTranscript") {
                    self.pendingSourceContextInterjectionIds.remove(identity)
                    guard let window else {
                        self.scheduleSourceWindowTranscription(
                            for: interjection, item: item, canonicalSourceURL: canonicalSourceURL,
                            anchorMediaTimeMs: anchorMediaTimeMs, reportsResult: reportsResult)
                        return
                    }
                    self.run { engine in
                        self.snapshot = try engine.sourceWindowContextCompleted(interjectionId: interjection.id, sessionId: interjection.sessionId, timeline: window)
                        self.heardSourceWindows.discardInBackground(Self.marginIdentity(interjection)) // #652: the context is ready without it
                        self.refreshSelectedItemInBackground()
                        self.refreshMarginRow(sessionId: interjection.sessionId, interjectionId: interjection.id)
                        if reportsResult {
                            self.reportConfirmation(self.contextRetryResultMessage(sessionId: interjection.sessionId, interjectionId: interjection.id), answersRetryTap: true)
                        }
                        self.diagnostics[Self.marginDiagnosticKey("sourceWindowTranscription", interjection)] = "complete:stored_transcript"
                        self.diagnostics[Self.marginDiagnosticKey("sourceWindowContextProvenance", interjection)] = "stored_transcript"
                    }
                }
            }
            return true
        }
        scheduleSourceWindowTranscription(
            for: interjection, item: item, canonicalSourceURL: canonicalSourceURL,
            anchorMediaTimeMs: anchorMediaTimeMs, reportsResult: reportsResult)
        return true
    }

    /// The rest of `scheduleSourceWindowContextIfNeeded`, once no stored transcript answers it: the Margin's context
    /// comes from the audio the player heard around it (a stream), or from transcribing a window of the local file.
    private func scheduleSourceWindowTranscription(
        for interjection: Interjection,
        item: LibraryItemSummary,
        canonicalSourceURL: URL,
        anchorMediaTimeMs: Int,
        reportsResult: Bool
    ) {
        // A silent mark never raises the speech-recognition question (#3793, #6854): without an answer already given,
        // its words wait for a transcript.
        if interjection.mark != nil, !SpeechRecognitionAccess.isAuthorized { return }
        // A written Margin never asks either; with no answer yet its row says there are no words, not "coming".
        if interjection.keepsSourceWords == true, !reportsResult, !SpeechRecognitionAccess.isAuthorized {
            markSourceWindowUnavailable(interjection, diagnostic: "skipped:speech_not_authorized")
            return
        }
        let transcriptionURL = (item.media?.sourceType == .nativeMediaFile ? resolvedOwnedAudiobookURL(for: item) : nil)
            ?? importedPodcastRecipientLocalURLs[item.id]
            ?? podcastDownloadCoordinator?.validatedLocalURL(for: item.id)
            ?? canonicalSourceURL
        // Retry on a typed Margin while the question has never been answered: transcription would only hold, and a source
        // window's hold raises no card (`HeldTranscription.makesAskOwed`), so the listener's own tap asks (#6854).
        if reportsResult, interjection.keepsSourceWords == true, SpeechRecognitionAccess.state == .notDetermined,
           transcriptionURL.isFileURL || heardSourceWindows.segments(for: Self.marginIdentity(interjection)) != nil {
            SpeechAskController.shared.heldRetries.hold(.sourceWindow, key: Self.marginIdentity(interjection)) { [weak self] in
                self?.scheduleSourceWindowContextIfNeeded(for: interjection)
            }
            SpeechAskController.shared.getTranscript(on: .detail, model: self)
            return
        }
        if !transcriptionURL.isFileURL {
            // #156: a window can't be cut from a stream after the fact (AVFoundation stops the export). Use the minute
            // either side of the Margin that the player's tap kept, once handed over.
            if heardSourceWindows.segments(for: Self.marginIdentity(interjection)) != nil {
                transcribeHeardSourceWindow(for: interjection, itemId: item.id, reportsResult: reportsResult)
            } else if reportsResult {
                // A manual retry comes long after the heard audio was used or dropped.
                reportWarning("Context for a streamed episode comes from the audio around the Margin as you heard it, and that's no longer available. Download the episode to recover it.", answersRetryTap: true)
            } else {
                awaitHeardSourceWindow(for: interjection)
            }
            return
        }
        if reportsResult { reportConfirmation("Recovering source context…", answersRetryTap: true) }
        diagnostics[Self.marginDiagnosticKey("sourceWindowTranscription", interjection)] = "scheduled"
        // A stream URL returned above, so this is always a local file.
        let provenance = "downloaded_local_audio"
        diagnostics[Self.marginDiagnosticKey("sourceWindowContextProvenance", interjection)] = provenance
        pendingSourceContextInterjectionIds.insert(Self.marginIdentity(interjection))
        run { engine in
            snapshot = try engine.sourceWindowContextPending(interjectionId: interjection.id, sessionId: interjection.sessionId)
            refreshSelectedItemInBackground()
        }
        // #871: at most two of these run at once, nearest the playhead first (a finished download used to start one per Margin).
        let identity = Self.marginIdentity(interjection)
        sourceWindowJobQueue.enqueue(id: identity, anchorMediaTimeMs: anchorMediaTimeMs, playhead: { [weak self, itemId = item.id] in
            // Asked each time the queue picks a job, so a seek while jobs wait is followed. A retry the listener
            // asked for goes first; otherwise the order follows the playhead of the episode that's playing.
            if reportsResult { return anchorMediaTimeMs }
            guard let self, self.snapshot.itemId == itemId else { return nil }
            return self.snapshot.currentMediaTimeMs
        }) { [weak self, interjectionId = interjection.id, itemId = item.id, durationMs = item.media?.durationMs, windowBeforeMs = sourceWindowContextBeforeMs, windowAfterMs = sourceWindowContextAfterMs] in
            guard let self else { return }
            // Every way out clears the mark, so a failure inside `run` can't leave the Margin stuck as pending.
            defer { self.pendingSourceContextInterjectionIds.remove(identity) }
            let request = PostResumeAudioSampleRequest(
                interjectionId: interjectionId,
                sessionId: interjection.sessionId,
                itemId: itemId,
                anchorMediaTimeMs: anchorMediaTimeMs,
                targetDurationMs: PodcastAnchorEvidenceGenerator.flankDurationMs
            )
            // It may have waited in line a while. A Margin deleted meanwhile (kept, with status "deleted") has nothing to recover.
            guard let stored = self.storedInterjection(request: request), stored.status != "deleted" else { return }
            do {
                let analysis = try await self.sourceTranscriptionClient.transcribeSourceAudioWindowWithEvidence(
                    url: transcriptionURL,
                    itemId: itemId,
                    anchorMediaTimeMs: anchorMediaTimeMs,
                    durationMs: durationMs,
                    windowBeforeMs: windowBeforeMs,
                    windowAfterMs: windowAfterMs, for: .sourceWindow
                )
                let reference = await SourceWindowReferenceEvidence.generate(
                    from: analysis,
                    anchorMediaTimeMs: anchorMediaTimeMs,
                    outputDirectory: Result { try self.podcastAnchorEvidenceDirectory(for: request) },
                    idPrefix: self.podcastAnchorEvidenceID(request: request, suffix: "source-window")
                )
                let completed = self.run { engine in
                    self.snapshot = try engine.sourceWindowContextCompleted(interjectionId: interjectionId, sessionId: interjection.sessionId, timeline: analysis.timeline)
                    self.heardSourceWindows.discardInBackground(identity) // #652: the context is ready without it
                }
                guard completed else { return }
                // The evidence is saved off the main thread after the engine's own save (#2509); the refresh below reads both.
                if !reference.evidence.isEmpty {
                    do {
                        try await self.persistPodcastAnchorEvidence(
                            request: request,
                            evidence: reference.evidence,
                            sourceExactEditionSHA256: nil
                        )
                    } catch {
                        self.reportFailure(error)
                        return
                    }
                }
                self.run { _ in
                    self.refreshSelectedItemInBackground()
                    self.refreshMarginRow(sessionId: interjection.sessionId, interjectionId: interjectionId)
                    self.diagnostics[Self.marginDiagnosticKey("sourceWindowTranscription", sessionId: interjection.sessionId, interjectionId: interjectionId)] = "complete:speech_window"
                    self.diagnostics[Self.marginDiagnosticKey("sourceWindowContextProvenance", sessionId: interjection.sessionId, interjectionId: interjectionId)] = provenance
                    self.diagnostics[Self.marginDiagnosticKey("sourceWindowSignature", sessionId: interjection.sessionId, interjectionId: interjectionId)] = reference.evidence.isEmpty
                        ? "unavailable:\(reference.failure ?? "temporary_audio_unavailable")"
                        : "complete:\(reference.evidence.count)"
                    if reportsResult {
                        self.reportConfirmation(self.contextRetryResultMessage(sessionId: interjection.sessionId, interjectionId: interjectionId), answersRetryTap: true)
                    }
                }
            } catch {
                // #4715: the hold is no failure. The Margin stays pending and Allow schedules it again; the defer clears the mark.
                self.noteSourceWindowHeld(interjection, error: error)
                let failed = "failed:\(SafeErrorText.describe(error))"
                guard SourceWindowTranscriptionOutcome(hasWords: false, held: HeldTranscription.isHold(error)) == .unavailable else {
                    self.diagnostics[Self.marginDiagnosticKey("sourceWindowTranscription", interjection)] = "waiting:speech_recognition"
                    return self.whenSourceWindowDeclined(interjection, diagnostic: failed)
                }
                self.diagnostics[Self.marginDiagnosticKey("sourceWindowContextProvenance", sessionId: interjection.sessionId, interjectionId: interjectionId)] = "unavailable"
                self.markSourceWindowUnavailable(interjection, diagnostic: failed)
                if reportsResult {
                    self.reportWarning(ListenerErrorText.line(prefix: "Source context could not be recovered:", error: error), answersRetryTap: true)
                }
                // Source-window context is redundant, best-effort evidence: the Margin and its timestamp are durable and the Timeline
                // shows the retry state, so this expected degradation is no global error banner after every Margin.
            }
        }
    }

    func retrySourceWindowContexts(itemId: String) {
        guard let store else { return }
        // The item's Margins in one read, every Margin filed under it as `deleteItem` counts them; the loop this replaced opened each session (#2506).
        let interjections = (try? store.loadInterjections(itemId: itemId)) ?? []
        for interjection in interjections where interjection.canHaveSourceContext
            && interjection.status != "deleted"
            && interjection.anchorContextStatus != .ready
            && !pendingSourceContextInterjectionIds.contains(Self.marginIdentity(interjection)) {
            scheduleSourceWindowContextIfNeeded(for: interjection)
        }
    }

    /// `capturesAnchorEvidence` is false for a Margin moved from a live session (#4233): its recording was not made while
    /// the item played, so no fingerprint of the item is taken for it, and a friend places it by time alone.
    func scheduleTranscription(for interjection: Interjection, capturesAnchorEvidence: Bool = true) {
        guard let audioPath = interjection.audioPath else { return }
        recordAnchorCaptureDiagnostics(for: interjection)
        switch capturesAnchorEvidence ? interjection.podcastAnchorEvidenceCaptureStatus : .ready {
        case .pendingPostResumeSample:
            diagnostics[Self.marginDiagnosticKey("podcastAnchorEvidence", interjection)] = "sampling:decoded_playback_post_resume"
        case .pendingExactLocalCapture:
            diagnostics[Self.marginDiagnosticKey("podcastAnchorEvidence", interjection)] = "sampling:exact_local_playback_edition"
        case .ready:
            break
        case .unavailable, nil:
            schedulePodcastAnchorEvidenceCapture(for: interjection)
        }
        let audioEvidenceKey = Self.marginDiagnosticKey("interjectionAudioAtCapture", interjection)
        let supportDirectory = try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        )
        Task.detached(priority: .utility) { [weak self] in
            let evidence = Self.interjectionAudioEvidence(for: audioPath, applicationSupportDirectory: supportDirectory)
            await MainActor.run { self?.diagnostics[audioEvidenceKey] = evidence }
        }
        diagnostics[Self.marginDiagnosticKey("interjectionTranscription", interjection)] = "scheduled"
        let store = try? requireStore()
        runningTranscriptions.started(Self.marginIdentity(interjection))
        Task {
            // The words as stored when the job starts: an answer that lands after they change is dropped (#7241).
            let basis = MarginWordsBasis((try? await Self.offMain {
                try store?.loadInterjection(id: interjection.id, sessionId: interjection.sessionId)
            }) ?? interjection)
            do {
                let alignedTranscript = try await alignedInterjectionTranscriptionHandler?(audioPath)
                // Only a Margin the spoken phrase ended loses it from its audio and words (#3940, PR 4). The cut copy is
                // swapped in once the words are saved; any doubt keeps everything.
                let endPhraseCut = await MarginEndPhraseSaving.prepare(
                    audioURL: Self.resolvedInterjectionAudioURL(for: audioPath, applicationSupportDirectory: supportDirectory),
                    transcript: alignedTranscript,
                    isSwitchedOn: MarginEndPhraseSaving.isSwitchedOn(),
                    endedByPhrase: MarginEndPhraseEndLedger.shared.consumeEndedByPhrase(interjectionId: interjection.id)
                )
                let savedTranscript = MarginEndPhraseSaving.wordsToSave(heard: alignedTranscript, prepared: endPhraseCut)
                let transcript: String
                if let savedTranscript {
                    transcript = savedTranscript.text
                } else {
                    transcript = try await interjectionTranscriptionHandler(audioPath)
                }
                await MainActor.run {
                    defer { runningTranscriptions.ended(Self.marginIdentity(interjection)) }
                    // A moved Margin whose move was undone meanwhile has no row any more (#4233 Design 2.9.2): the job
                    // ends quietly, with no failure and no write.
                    if LiveMarginMoving.wasTakenBack(interjection.id) {
                        MarginEndPhraseSaving.finish(endPhraseCut, wordsSaved: false)
                        retryingInterjectionTranscriptionIds.remove(Self.marginIdentity(interjection))
                        return
                    }
                    var isLate = false
                    let wordsSaved = run { engine in
                        if let savedTranscript {
                            snapshot = try engine.transcriptionCompleted(
                                interjectionId: interjection.id,
                                sessionId: interjection.sessionId,
                                alignedTranscript: savedTranscript,
                                basedOn: basis
                            )
                        } else {
                            snapshot = try engine.transcriptionCompleted(
                                interjectionId: interjection.id,
                                sessionId: interjection.sessionId,
                                transcript: transcript,
                                basedOn: basis
                            )
                        }
                        isLate = engine.lastTranscriptionWasLate
                        if isLate {
                            diagnostics[Self.marginDiagnosticKey("interjectionTranscription", interjection)] = "dropped:words_changed"
                            withdrawRetryOffer(Self.transcriptionRetryKey(interjection))
                            if feedbackEvent?.answersRetryTap == true, feedbackEvent?.message == TranscriptionFailureWording.retranscribing {
                                reportConfirmation(TranscriptionFailureWording.keptYourWords, answersRetryTap: true)
                            }
                            return
                        }
                        refreshSelectedItemInBackground()
                        refreshMarginRow(sessionId: interjection.sessionId, interjectionId: interjection.id)
                        diagnostics[Self.marginDiagnosticKey("interjectionTranscription", interjection)] = "complete"
                        withdrawRetryOffer(Self.transcriptionRetryKey(interjection))
                        // A Retry the listener tapped is answered on the banner that says it is running (#5418).
                        if feedbackEvent?.answersRetryTap == true, feedbackEvent?.message == TranscriptionFailureWording.retranscribing {
                            reportConfirmation(TranscriptionFailureWording.retranscribed, answersRetryTap: true)
                        } else {
                            reportSuccess(TranscriptionFailureWording.retranscribed)
                        }
                    }
                    MarginEndPhraseSaving.finish(endPhraseCut, wordsSaved: wordsSaved && !isLate)
                    if wordsSaved, !isLate, let savedTranscript { offerPauseComparison(after: interjection, words: savedTranscript) } // #7152
                    retryingInterjectionTranscriptionIds.remove(Self.marginIdentity(interjection))
                    scheduleSourceWindowContextIfNeeded(for: interjection)
                }
            } catch {
                await MainActor.run {
                    defer { runningTranscriptions.ended(Self.marginIdentity(interjection)) }
                    guard !LiveMarginMoving.wasTakenBack(interjection.id) else {
                        retryingInterjectionTranscriptionIds.remove(Self.marginIdentity(interjection))
                        return
                    }
                    let failure = String(describing: error)
                    let diagnostic = SafeErrorText.describe(error)
                    let wasRetry = retryingInterjectionTranscriptionIds.contains(Self.marginIdentity(interjection))
                    noteTranscriptionWaitsForAnswer(interjection, failure: failure) // before the row refreshes: it reads "No transcript yet."
                    if wasRetry {
                        recordFailedRetry(of: interjection, failure: failure, diagnostic: diagnostic)
                        presentTranscriptionFailure(TranscriptionFailureWording.notice(error: failure, isRetry: true), for: interjection)
                    } else if !hasTranscript(interjection) { // another job's words landed first: nothing failed for the listener
                        run { engine in
                            snapshot = try engine.transcriptionFailed(interjectionId: interjection.id, sessionId: interjection.sessionId, error: diagnostic)
                            refreshSelectedItemInBackground()
                            refreshMarginRow(sessionId: interjection.sessionId, interjectionId: interjection.id)
                            diagnostics[Self.marginDiagnosticKey("interjectionTranscription", interjection)] = "failed:\(diagnostic)"
                            diagnostics["lastInterjectionTranscriptionFailure"] = "\(interjection.id):\(diagnostic)"
                            presentTranscriptionFailure(TranscriptionFailureWording.notice(error: failure, isRetry: false), for: interjection)
                        }
                    }
                    retryingInterjectionTranscriptionIds.remove(Self.marginIdentity(interjection))
                    scheduleSourceWindowContextIfNeeded(for: interjection)
                }
            }
        }
    }

    /// A diagnostics string only, so it reads the file (size, and an `AVAudioFile` open for the length) off the main actor (#2510).
    nonisolated static func interjectionAudioEvidence(for path: String, applicationSupportDirectory: URL?) -> String {
        guard let url = resolvedInterjectionAudioURL(for: path, applicationSupportDirectory: applicationSupportDirectory) else {
            return "duration_ms=unknown;bytes=unknown"
        }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
        #if canImport(AVFoundation)
        if let audioFile = try? AVAudioFile(forReading: url), audioFile.processingFormat.sampleRate > 0 {
            let durationMs = Int((Double(audioFile.length) / audioFile.processingFormat.sampleRate * 1000).rounded())
            return "duration_ms=\(durationMs);bytes=\(bytes)"
        }
        #endif
        return "duration_ms=unknown;bytes=\(bytes)"
    }
}
