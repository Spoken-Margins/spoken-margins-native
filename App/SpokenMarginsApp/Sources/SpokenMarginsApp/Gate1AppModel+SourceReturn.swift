import Foundation
import SessionKit

/// The return to the source after a Margin's voice, which survives a refused start (#4110).
extension Gate1AppModel {
    /// One retrier for the app: a return that starts over replaces one still waiting.
    static let marginReturnResume = MarginReturnResume()

    /// The last step of `resumePlayback()`, kept here so the hot file doesn't grow (#4110).
    func startSourceAgain(returningFromMargin: Bool) {
        if returningFromMargin, !sourceMayReturnAfterSleepTimer {
            recordDeveloperDiagnostic("sleepTimer.heldSource", ["route": "margin_return"])
            return
        }
        if !returningFromMargin { PlayQueueController.heldSourceEnd = nil } // the listener's own Play
        if returningFromMargin, moveQueueOnAfterReview() || resumeSourceAfterMargin() { return }
        // Play gives back a place a catch-up run kept, and says so in place of "Resumed." (#5238).
        let gaveBack = returningFromMargin ? false : settleCatchUpPlace(trigger: "play", reports: true)
        run { engine in
            snapshot = try engine.resumePlayback()
            refreshSelectedItemInBackground() // like pause(): the icon flips without waiting for the item reload (#2098)
            if !gaveBack { reportSuccess("Resumed.") }
        }
    }

    /// `resumePlayback()`'s first owners of Play, kept here so the hot file doesn't grow: a friend's Margin, a Margin
    /// moment or review, your own Margin's voice, or a Skim summary, in that order. Returns true when one took it.
    /// Each resume goes through its unpause setter, which ends a sleep timer's hold, so when that voice or summary ends
    /// the source plays on, even after the timer ran out while it was paused (#6391, audit of #6394 on a3f6137).
    func resumePausedVoiceOrSummary() -> Bool {
        let resumesConductor = marginMomentConductor?.isVoicePaused == true
        let resumesOwn = ownMarginVoiceHasTransport && ownMarginVoiceIsPaused
        guard playingImportedCommentary != nil || resumesConductor || resumesOwn || snapshot.skimBridgeState != nil else {
            return false
        }
        if playingImportedCommentary != nil {
            setImportedCommentaryPaused(false)
        } else if resumesConductor {
            setMarginMomentVoicePaused(false)
        } else if resumesOwn {
            setOwnMarginPaused(false)
        } else {
            setSkimBridgePaused(false)
        }
        return true
    }

    /// `playPause()` on a Margin's voice, kept here so the hot file doesn't grow: a friend's Margin (Pause while it
    /// sounds or loads; Play, or Retry after a failure, otherwise, #941), a moment or review's voice, or your own
    /// Margin's voice. Returns true when one took the press. Play on a paused one ends the sleep timer's hold through
    /// its unpause setter (#6391).
    func playPauseMarginVoice() -> Bool {
        if playingImportedCommentary != nil {
            setImportedCommentaryPaused(importedCommentaryPhase.showsPause)
            return true
        }
        if let conductor = marginMomentConductor, conductor.isPlayingVoice {
            setMarginMomentVoicePaused(!conductor.isVoicePaused)
            return true
        }
        if ownMarginVoiceHasTransport {
            setOwnMarginPaused(!ownMarginVoiceIsPaused)
            return true
        }
        return false
    }

    /// Starts the paused source again. Returns false only when there is no engine yet, so the caller's plain path runs.
    /// A refusal (iOS declining the audio session in the background) is recorded as `margin.return_resume`, retried
    /// with the interruption retrier's waits while the source is still paused where it was, and, when every retry is
    /// refused or the retry window has passed with the source still paused, shown as a banner with a Retry button.
    /// Nothing is shown for a refusal a retry cures.
    /// While a written Margin is open nothing is tried or shown: its Save or Cancel play the source (#6913).
    func resumeSourceAfterMargin() -> Bool {
        guard engine != nil else { return false }
        let sessionId = snapshot.sessionId
        let targetId = snapshot.targetId
        let pausedAtMs = snapshot.currentMediaTimeMs // a seek or skip by the listener moves this, and then the source is theirs; a Play cancels the retry outright (snapshotDidChange), since a Play and Pause in one place leaves it unchanged
        // A text or PDF source has no media time, so its place is the text offset and progress.
        let pausedAtText = snapshot.currentTextStart
        let pausedAtPercent = snapshot.progressPercent
        let sourceIsStillOwed: @MainActor () -> Bool = { [weak self] in
            self?.sourceIsStillOwedAfterMargin(sessionId: sessionId, targetId: targetId, pausedAtMs: pausedAtMs,
                                         pausedAtText: pausedAtText, pausedAtPercent: pausedAtPercent) ?? false
        }
        let refusedPlace = engine.map { InterruptionRetryPlace(snapshot: snapshot, engine: $0) }
        let resumedAtOnce = Self.marginReturnResume.resume(
            stillWaiting: sourceIsStillOwed,
            writtenMarginTakesIt: { [weak self] retrying in
                guard let self, let engine = self.engine else { return false }
                if retrying, refusedPlace?.mayHandOverToWrittenCapture(snapshot) != true { return false }
                return engine.deferResumeToWrittenCapture()
            },
            attempt: { [weak self] in
                guard let self, let engine = self.engine else { throw SessionKitError.invalidCommandForState("resumePlayback") } // read now: the engine can be replaced while a retry waits
                try hangTelemetry.labels.scoped(Self.engineRunLabel(caller: "resumeSourceAfterMargin")) {
                    snapshot = try engine.resumePlayback()
                }
                refreshSelectedItemInBackground()
            },
            report: { [weak self] event in
                guard let self else { return }
                recordDeveloperDiagnostic(MarginReturnResume.Event.recordKind, event.fields)
                switch event {
                case .resumedOnRetry:
                    reportSuccess("Resumed.")
                case .gaveUp:
                    reportPausedAfterMargin()
                case .abandoned:
                    // Either the listener took over, or the app was suspended while it waited (the likely locked phone).
                    // Only the second leaves the source paused where it was, so only then is the listener told.
                    if sourceIsStillOwed() { reportPausedAfterMargin() }
                case .failed, .retryFailed, .deferredToWrittenMargin:
                    break
                }
            }
        )
        if resumedAtOnce { reportSuccess("Resumed.") }
        return true
    }

    /// False after the sleep timer ended this session's listening and before the listener started anything (Play, a
    /// Margin, a moment or review, a recording, a new timer, another item): a voice or a Skim summary that was under way
    /// ends and leaves it paused. Every return the listener didn't ask for reads this one rule (#6391).
    var sourceMayReturnAfterSleepTimer: Bool {
        sleepTimerFade.sourceHold.allowsReturnOnItsOwn(sessionId: snapshot.sessionId)
    }

    private func reportPausedAfterMargin() {
        reportFailure(
            "Playback paused after the Margin and could not resume. Tap Retry to carry on.",
            retry: UserFeedbackEvent.Retry(key: "margin-return-resume", action: { [weak self] in self?.resumePlayback() })
        )
    }

    /// True while the source sits paused where the Margin left it and nothing else has the transport. The same owners
    /// `resumePlayback()` hands Play to before it starts the source: a Margin or moment voice, your own Margin's voice,
    /// a Skim bridge, a recording; and not an offer card up (the offer paused the source). A text or PDF source is
    /// held to its text offset and progress, since it has no media time.
    private func sourceIsStillOwedAfterMargin(sessionId: String?, targetId: String?, pausedAtMs: Int?,
                                              pausedAtText: Int?, pausedAtPercent: Int) -> Bool {
        snapshot.status == .paused && snapshot.sessionId == sessionId && snapshot.targetId == targetId
            && snapshot.currentMediaTimeMs == pausedAtMs && snapshot.currentTextStart == pausedAtText
            && snapshot.progressPercent == pausedAtPercent && !snapshot.isRecording
            && pendingImportedCommentary == nil && playingImportedCommentary == nil && !marginVoiceIsHeldForRecording
            && marginMomentConductor?.isPlayingVoice != true && marginMomentConductor?.isVoicePaused != true
            && !ownMarginVoiceHasTransport && snapshot.skimBridgeState == nil
            && sourceMayReturnAfterSleepTimer // a retry still waiting when the sleep timer ends gives up quietly
    }
}
