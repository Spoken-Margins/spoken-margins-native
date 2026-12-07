import Foundation
import SessionKit
import SessionKitAudio

extension Gate1AppModel {
    /// Tries a podcast or publisher recording's resume again when iOS refuses to reactivate the session (#2183).
    /// One per process: a stored property can't live in an extension, and Gate1AppModel is capped (hot-file ratchet).
    static let mediaInterruptionResumeRetrier = InterruptionResumeRetrier()

    /// Shows what came of an interruption's resume request in diagnostics, and logs it in the
    /// timestamped playback events beside the interruption itself (#538).
    func noteSpeechInterruptionResume(_ outcome: SpeechInterruptionResume) {
        diagnostics["speechPlaybackInterruption"] = outcome.diagnostic
        recordDeveloperDiagnostic(outcome.kind, outcome.fields)
    }

    /// Logs the resume once `resumePlayback()` returned without throwing. A starting snapshot is
    /// held until playback plays or fails, so a resume that never makes sound isn't logged as one.
    func noteSpeechInterruptionResumeReturned() {
        guard let outcome = speechInterruptionResumeWatch.resumeReturned(snapshot) else {
            diagnostics["speechPlaybackInterruption"] = "resume_starting"
            return
        }
        noteSpeechInterruptionResume(outcome)
    }

    /// Called on every snapshot change; logs a held resume once it settles.
    func settleSpeechInterruptionResume() {
        guard let outcome = speechInterruptionResumeWatch.snapshotChanged(snapshot) else { return }
        noteSpeechInterruptionResume(outcome)
    }

    func handleMediaPlaybackInterruption(_ event: AudioPlaybackInterruptionEvent) {
        // A podcast's interruption left no line in the export, so a pause by Siri or dictation looked like the app's own
        // (#4926). One line each way; an end that iOS does not ask to resume reaches no handler, so a `began` with no
        // `ended` after it is that case.
        defer {
            recordDeveloperDiagnostic(
                event == .endedResumeRequested ? "media.interruption_ended" : "media.interruption_began",
                ["outcome": diagnostics["mediaPlaybackInterruption"] ?? "none"]
            )
        }
        switch event {
        case .began, .stalled: // `.stalled` comes only from the on-device voice (#5926); a recording never sends it
            Self.mediaInterruptionResumeRetrier.cancel()
            guard snapshot.status.isPlaybackActive, let engine else {
                diagnostics["mediaPlaybackInterruption"] = "pause_skipped"
                return
            }
            do {
                snapshot = try engine.reconcileSystemInitiatedPause()
                refreshSelectedItemInBackground()
                diagnostics["mediaPlaybackInterruption"] = "paused"
                watchForMusicTakeover { try $0.resumePlaybackAfterInterruption() } // music started over the item (#4677)
            } catch {
                diagnostics["mediaPlaybackInterruption"] = "pause_failed:\(SafeErrorText.describe(error))"
                reportWarning("Playback could not be paused cleanly after the audio route changed.")
            }
        case .endedResumeRequested:
            endMusicTakeoverWatch()
            guard snapshot.status == .paused, let engine else {
                diagnostics["mediaPlaybackInterruption"] = "resume_skipped"
                return
            }
            // A written Margin is open: Save or Cancel plays the item, so this is neither a failure nor a retry (#4831).
            if engine.deferResumeToWrittenCapture() {
                diagnostics["mediaPlaybackInterruption"] = "resume_deferred_to_written_margin"
                return
            }
            do {
                snapshot = try engine.resumePlaybackAfterInterruption()
                refreshSelectedItemInBackground()
                diagnostics["mediaPlaybackInterruption"] = "resumed"
            } catch {
                diagnostics["mediaPlaybackInterruption"] = "resume_failed:\(InterruptionResumeRetrier.describe(error))"
                retryMediaResumeAfterInterruption(after: error, engine: engine)
            }
        }
    }

    /// iOS can refuse to reactivate the session for a moment after another app lets go of it, most often in the
    /// background or in Low Power Mode. Tries again a few times while the item is still paused where it was, then
    /// leaves it paused and says why (#2183).
    private func retryMediaResumeAfterInterruption(after error: Error, engine: SessionEngine) {
        // Where it paused, and where the refused resume stepped it back to. A seek or skip, or a Play and Pause by the
        // listener, moves it, and then the item is theirs.
        let place = InterruptionRetryPlace(snapshot: snapshot, engine: engine)
        Self.mediaInterruptionResumeRetrier.begin(
            after: error,
            stillWaiting: { [weak self] in
                guard let self else { return false }
                return place.stillWaiting(snapshot)
            },
            // A written Margin opened while the retries ran: Save or Cancel plays the item, so the retries stop (#4846).
            handOver: { [weak self] in
                guard let self, place.mayHandOverToWrittenCapture(snapshot) else { return false }
                return engine.deferResumeToWrittenCapture()
            },
            attempt: { [weak self] in
                guard let self else { return }
                snapshot = try engine.resumePlaybackAfterInterruption()
                refreshSelectedItemInBackground()
            },
            report: { [weak self] outcome in
                guard let self else { return }
                switch outcome {
                case .resumed(let attempt):
                    diagnostics["mediaPlaybackInterruption"] = "resumed_on_retry_\(attempt)"
                case .retryFailed(let attempt, let reason):
                    diagnostics["mediaPlaybackInterruption"] = "resume_retry_\(attempt)_failed:\(reason)"
                case .gaveUp(let attempts, let reason):
                    diagnostics["mediaPlaybackInterruption"] = "resume_gave_up_after_\(attempts)_retries:\(reason)"
                    reportWarning("Playback paused after the interruption. Tap Play to resume.")
                case .abandoned(let attempts):
                    diagnostics["mediaPlaybackInterruption"] = "resume_retry_abandoned_after_\(attempts)"
                case .deferred(let attempts):
                    diagnostics["mediaPlaybackInterruption"] = "resume_deferred_to_written_margin_after_\(attempts)_retries"
                }
                recordDeveloperDiagnostic("media.interruption_resume", ["outcome": diagnostics["mediaPlaybackInterruption"] ?? "none"])
            }
        )
    }

    func handleSpeechPlaybackInterruption(_ event: AudioPlaybackInterruptionEvent) {
        let stalled = event == .stalled
        switch event {
        case .began, .stalled:
            // `.stalled`: the on-device voice paused itself on a silent player (#5926). The engine pauses at the kept
            // place exactly as for an interruption (the same save it had before #5926), then `markStalledPause` says why
            // and drops the resume point: the Now pane, the mini player and one banner with Retry tell the listener
            // (`noteStartGaveUp`, run on the snapshot change). No music-takeover watch: nothing will end a stall.
            // A progress tick may already have read the client's pause (the event hops to the main actor). That pause
            // is still this stall: it only needs the reason, or the listener gets no word. A leftover unrelated failure
            // string doesn't make it something else (`PlaybackStartGaveUp.stallPauseNeedsReason`).
            if stalled, PlaybackStartGaveUp.stallPauseNeedsReason(playbackStartForGiveUp), let engine {
                snapshot = engine.markStalledPause(reason: Self.stallPauseReason)
                diagnostics["speechPlaybackInterruption"] = "stall_paused_after_tick"
                return
            }
            if !stalled {
                // Counted so a device report can show whether chunk-boundary pauses (#183) come
                // from audio interruptions.
                diagnostics["speechPlaybackInterruptionCount"] = "\(Int(diagnostics["speechPlaybackInterruptionCount"] ?? "0").map { $0 + 1 } ?? 1)"
            }
            guard snapshot.status.isPlaybackActive, let engine else {
                diagnostics["speechPlaybackInterruption"] = stalled ? "stall_pause_skipped" : "pause_skipped"
                return
            }
            do {
                snapshot = try engine.reconcileSystemInitiatedPause()
                refreshSelectedItemInBackground()
                if stalled {
                    snapshot = engine.markStalledPause(reason: Self.stallPauseReason)
                    diagnostics["speechPlaybackInterruption"] = "stall_paused"
                } else {
                    diagnostics["speechPlaybackInterruption"] = "paused"
                    watchForMusicTakeover { try $0.resumePlayback() } // music started over the item (#4677)
                }
            } catch {
                diagnostics["speechPlaybackInterruption"] = "\(stalled ? "stall_" : "")pause_failed:\(SafeErrorText.describe(error))"
                reportWarning(stalled
                    ? "Playback could not be paused cleanly after the voice went silent."
                    : "Playback could not be paused cleanly after the audio route changed.")
            }
        case .endedResumeRequested:
            endMusicTakeoverWatch()
            guard snapshot.status == .paused, let engine else {
                noteSpeechInterruptionResume(.skipped)
                return
            }
            // A written Margin is open: Save or Cancel plays the item, so this is neither a failure nor a warning (#4831).
            if engine.deferResumeToWrittenCapture() {
                diagnostics["speechPlaybackInterruption"] = "resume_deferred_to_written_margin"
                return
            }
            do {
                snapshot = try engine.resumePlayback()
                refreshSelectedItemInBackground()
                noteSpeechInterruptionResumeReturned()
            } catch {
                noteSpeechInterruptionResume(.failed(reason: SafeErrorText.describe(error)))
                reportWarning("Playback paused after the interruption. Tap Play to resume.")
            }
        }
    }

    /// The reason the engine keeps for the on-device voice's stall pause (#5926).
    static let stallPauseReason = "on_device_voice_silent"
}
