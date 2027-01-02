import Combine
import Foundation
import SessionKit
import Security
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

/// Whether a spoken Margin is really being recorded, and what happens when it is not (#937).
///
/// `MarginCaptureWatcher` polls the recorder and `MarginCaptureSupervisor` decides. This extension
/// connects them to the model: the recording screen reads `recordingCaptureHealth` and says
/// "Recording" only while audio is arriving.
extension Gate1AppModel {
    func startCaptureWatch() {
        recordingCaptureHealth = .starting
        captureWatcher.start(
            reading: { [weak self] in self?.engine?.recordingCaptureReading() },
            restart: { [weak self] in try self?.engine?.restartRecordingCapture() },
            changed: { [weak self] health, restarts in self?.captureHealthChanged(health, restarts: restarts) },
            holdRecorder: { [weak self] in self?.engine?.pauseRecordingForReadyCue() },
            releaseRecorder: { [weak self] seconds in self?.engine?.resumeRecordingAfterReadyCue(after: seconds) }
        )
        gate2CompactControls.remoteCommandArrivalHandler = { [weak self] name in self?.noteRemoteCommandArrival(name) }
        headphoneEndGestureMonitor.begin()
    }

    func endCaptureWatch() {
        MarginOutcomeCuePlayer.shared.stop() // a dead microphone's repeating cue ends with the recording (#1977)
        headphoneEndGestureMonitor.stop()
        captureWatcher.stop()
        recordingCaptureHealth = .capturing
        gate2CompactControls.setMicrophone(.capturing)
    }

    func captureHealthChanged(_ health: MarginCaptureSupervisor.Health, restarts: Int) {
        let wasCapturing = recordingCaptureHealth == .capturing
        recordingCaptureHealth = health
        gate2CompactControls.setMicrophone(health.liveActivityMicrophone)
        var fields = hangTelemetry.labels.scoped("capture.healthDiagnostics") { engine?.recordingCaptureDiagnostics() ?? [:] }
        fields["health"] = health.diagnosticName
        fields["restarts"] = String(restarts)
        if let readyCue = captureWatcher.readyCueResult { fields["readyCue"] = readyCue }
        recordDeveloperDiagnostic("margin.capture.health", fields)
        diagnostics["lastVoiceCapture"] = Self.captureSummary(fields)
        switch health {
        case .capturing where !wasCapturing:
            // Recovery from a dead microphone lands here too: the repeating cue ends with it (#1977).
            MarginOutcomeCuePlayer.shared.stop()
            reportSuccess("Recording Margin.")
        case .notCapturing:
            // The source is paused for the recording, so a dead microphone is otherwise silence: say so, softly, until the listener acts (#1977).
            playOutcomeCue(.micStopped)
            reportFailure(captureWatcher.hasKeepableAudio
                ? Self.keptAudioMessage
                : "The microphone isn't recording, so nothing is being saved. Tap Try again, or cancel and write the Margin instead.")
        default:
            MarginOutcomeCuePlayer.shared.stop()
        }
        // The health may be unchanged while only the keepable state flipped: redraw for Try again.
        objectWillChange.send()
    }

    /// The listener tapped Try again on a recording screen that says the microphone isn't recording.
    func retryMicrophone() {
        guard snapshot.isRecording else { return }
        // The new recorder starts inside `retry()`: the microphone cue has to have ended first, or its tail opens the
        // new file. Stopping it can wait on the audio system, so the restart waits for the stop, not the main thread.
        captureWatcher.retry(afterStopping: { MarginOutcomeCuePlayer.shared.stop(then: $0) }) { [weak self] in
            self?.retryMicrophoneOnceCueHasStopped()
        }
    }

    private func retryMicrophoneOnceCueHasStopped() {
        guard snapshot.isRecording else { return }
        if captureWatcher.retry() {
            lastError = nil
        } else {
            // Speech arrived since the last poll: a restart would delete it. Redraw without Try again.
            if case .notCapturing = captureWatcher.health {
                playOutcomeCue(.micStopped) // nothing restarted, so the microphone is still stopped
                if lastError != Self.keptAudioMessage { reportFailure(Self.keptAudioMessage) }
            }
            objectWillChange.send()
        }
    }

    private static let keptAudioMessage = "The microphone stopped partway. What you said before is kept if you tap Save."

    /// Try again restarts the recorder and deletes what it holds, so it is not offered once the
    /// recording holds audio worth saving. `retryMicrophone()` checks the recorder again itself.
    var canRetryMicrophone: Bool { snapshot.isRecording && captureWatcher.canRetry }

    /// The recording stopped partway but holds speech: Save keeps it.
    var recordingHasKeepableAudio: Bool { snapshot.isRecording && captureWatcher.hasKeepableAudio }

    /// What saving the recording would keep. An empty recording is discarded here, not saved: nil means it was.
    func verdictForSavingRecording() -> MarginCaptureSupervisor.SaveVerdict? {
        let verdict = captureWatcher.saveVerdict()
        recordFinalCaptureDiagnostics(verdict.rawValue)
        guard verdict == .discardEmpty else { return verdict }
        discardEmptyRecording()
        return nil
    }

    /// Finish from the Lock Screen, a Live Activity or a widget goes around `finishInterjection()`, so it
    /// asks here first. Nil means the recording was empty and is gone: Finish must not save it. Cancel from
    /// there is logged. Every other command passes.
    func verdictForCompactCommand(_ command: CompactControlCommand) -> MarginCaptureSupervisor.SaveVerdict? {
        if command == .cancelInterjection { recordFinalCaptureDiagnostics("cancelled") }
        guard command == .finishInterjection, snapshot.isRecording else { return .save }
        return verdictForSavingRecording()
    }

    /// One line at the end of every recording, written while the recorder can still be asked: the audio it
    /// really took in against the time on the clock, the restarts, the route and category, and what happened
    /// to the Margin. `lastVoiceCapture` becomes this line, so a Margin that failed names its cause (#937).
    func recordFinalCaptureDiagnostics(_ outcome: String) {
        guard snapshot.isRecording, !captureWatcher.finalRecorded else { return }
        captureWatcher.finalRecorded = true
        var fields = engine?.recordingCaptureDiagnostics() ?? [:]
        fields["health"] = (captureWatcher.health ?? .capturing).diagnosticName
        fields["restarts"] = String(captureWatcher.restarts)
        fields["watchedCapturedMs"] = String(captureWatcher.capturedMs)
        fields["wallMs"] = String(captureWatcher.elapsedMs)
        fields["outcome"] = outcome
        recordDeveloperDiagnostic("margin.capture.final", fields)
        diagnostics["lastVoiceCapture"] = Self.captureSummary(fields)
    }

    private static func captureSummary(_ fields: [String: String]) -> String {
        fields.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ";")
    }

    /// Save was tapped on a recording that took in no audio: say so, and don't keep an empty voice as a Margin.
    private func discardEmptyRecording() {
        cancelInterjection(feeling: .warning) // one tap for the miss, not a cancel's and then a warning's
        playOutcomeCue(MarginOutcomeCue(verdict: .discardEmpty))
        reportFailure("Nothing was recorded, so no Margin was saved. The microphone didn't pick up any sound. Try again, or write the Margin instead.")
    }

    /// Every outcome cue goes through here (#1977). When the recorder ended by turning the audio session off, it
    /// handed the session back to another app's audio; a cue would turn it on again and leave that audio
    /// interrupted, so the ending stays silent and the diagnostics key says why.
    private func playOutcomeCue(_ cue: MarginOutcomeCue) {
        if engine?.recordingReleasedAudioSession() == true {
            MarginOutcomeCuePlayer.shared.stop()
            diagnostics["outcomeCue"] = "skipped:session_released"
            return
        }
        diagnostics["outcomeCue"] = MarginOutcomeCuePlayer.shared.play(cue)
    }

    /// The same cue, started without waiting for the audio system: reading the session and starting the player wait
    /// on the system's audio service, and the haptic and the message must not wait behind them. Cues and stops run
    /// in order on the player's own queue, so a later stop still ends this cue; the outcome is written to the
    /// diagnostics when it lands. The cue is still never configured against the audio session.
    private func startOutcomeCue(_ cue: MarginOutcomeCue) {
        if engine?.recordingReleasedAudioSession() == true {
            MarginOutcomeCuePlayer.shared.stop()
            diagnostics["outcomeCue"] = "skipped:session_released"
            return
        }
        MarginOutcomeCuePlayer.shared.play(cue) { [weak self] result in
            self?.diagnostics["outcomeCue"] = result
        }
    }

    /// Reports interrupted, unexpectedly short or unverified saved audio without claiming a capture cause.
    /// `finalizedRecordingIntegrity()` only hands back what the recorder measured when it stopped, so the verdict
    /// is known here with no file read; the labels name which step a stall is in.
    /// `playsBack` is hear it land's answer: its card and the Margin's own voice say it was saved, so a success banner
    /// would only cover the card (#6812). It is held back, and said if the playback doesn't start. A warning always shows.
    /// `expectsResume`: the Save was to play the item on. If the player refused, that is said after the save's own news,
    /// so neither warning covers the other (#7200).
    func reportMarginSaved(_ verdict: MarginCaptureSupervisor.SaveVerdict, playsBack: Bool = false, expectsResume: Bool = false) {
        let labels = hangTelemetry.labels
        let integrity = labels.scoped("marginSave.integrity") { () -> FinalizedRecordingIntegrity? in
            let integrity = engine?.finalizedRecordingIntegrity()
            if let integrity { recordDeveloperDiagnostic("margin.capture.finalized", integrity.diagnosticFields) }
            return integrity
        }
        let haptic: HapticKind, cue: MarginOutcomeCue, message: String, isWarning: Bool
        if let integrity, integrity.fileMs == nil {
            (haptic, cue, isWarning) = (.warning, .savedMaybeCut, true)
            message = "Margin saved, but its recording could not be checked. Please play it back."
        } else if (integrity?.qualifying(verdict) ?? verdict) == .saveCutShort {
            (haptic, cue, isWarning) = (.warning, MarginOutcomeCue(verdict: .saveCutShort), true)
            message = "Margin saved, but part of it may be missing."
        } else {
            (haptic, cue, isWarning) = (.saved, MarginOutcomeCue(verdict: .save), false)
            message = Self.marginSavedNews
        }
        labels.scoped("marginSave.haptic") { AppHaptics.play(haptic) }
        labels.scoped("marginSave.cue") { startOutcomeCue(cue) }
        labels.scoped("marginSave.status") {
            let paused = expectsResume && isLeftPaused
            HearItLandState.shared.savedNewsIsHeld = playsBack && !isWarning && !paused
            if paused { reportWarning("\(isWarning ? message : "Margin saved.") \(Self.tapPlayNews)", savesMargin: true) }
            else if isWarning { reportWarning(message, savesMargin: true) }
            else if playsBack {
                reportSuccess(message) // the status line and Diagnostics, no banner
                withdrawTranscriptionFailureCoveredBySave()
            }
            else { reportConfirmation(message, savesMargin: true) }
        }
    }

    // The capture state lives in `marginCapture` (#993); these are its old names, read-only. Writes go through it.
    var recordingPresentationContext: RecordingPresentationContext? { marginCapture.presentationContext }
    var isRequestingRecordingPermission: Bool { marginCapture.isRequestingPermission }
    var recordingPermissionDenied: Bool { marginCapture.permissionDenied }
    /// #783: the line shown before iOS's first microphone prompt.
    var microphonePrimer: MicrophonePrimer { marginCapture.primer }
    var isFinishingInterjection: Bool { marginCapture.isFinishing }
    var writtenMarginDraft: WrittenMarginDraft? { marginCapture.writtenDraft }

    func beginInterjection() {
        guard !isFinishingInterjection, !isMarginCaptureCoolingDown else { return }
        guard snapshot.skimBridgeState == nil else {
            reportWarning("Margins are unavailable while a scene summary is playing. Pause or cancel Skim first.")
            return
        }
        guard !recordingNavigationIsLocked, handOffPlayingMarginToRecording() else { return }
        noteCatchUp(.recordingStarted) // "Your Margin is saved" takes the caught-up card's slot (#4785)
        let voiceCaptureRequestID = marginCapture.beginVoiceRequest()
        AppHaptics.play(.started)
        statusMessage = "Starting Margin..."
        lastError = nil
        diagnostics["lastInterjectionTap"] = "begin"
        let requestedAt = Date()
        marginCapture.setPresentationContext(RecordingPresentationContext(
            snapshot: snapshot,
            startedAt: requestedAt
        ))
        let status = microphoneAccess.status()
        if status == .granted { pauseSourceOnTap(requestedAt: requestedAt) }
        // After the tap's pause, which reads the source's place now: the last tick can be half a second behind, and a
        // friend's Margin reached in that half second ends the one heard before it (#6350).
        suggestSharedMarginReply()
        holdPendingCardForCapture()
        noteFriendMarginAtTap()
        if status == .granted {
            diagnostics["lastMicrophonePermissionResult"] = "granted"
            let start: @MainActor @Sendable () -> Void = { [weak self] in
                self?.startInterjectionRecording(requestedAt: requestedAt, captureID: voiceCaptureRequestID)
            }
            if let preparer = recordingSessionPreparerForTap() {
                preparer.prepareRecordingSession(then: start)
            } else {
                microphoneAccess.record(start)
            }
            return
        }
        if let status, marginCapture.holdForPrimer(captureID: voiceCaptureRequestID, status: status) {
            diagnostics["lastMicrophonePermissionResult"] = "primer_shown"
            return
        }
        requestMicrophoneThenRecord(requestedAt: requestedAt, captureID: voiceCaptureRequestID)
    }

    /// #1696: a playing podcast stops on the tap itself, before the deferred start and the engine's anchor work,
    /// so the listener never talks over it however long the start takes. Cancel (or a failed start) puts it back.
    private func pauseSourceOnTap(requestedAt: Date) {
        guard let engine else { return }
        let before = snapshot
        snapshot = engine.pauseSourceForInterjection(request: .tapped(at: requestedAt))
        noteSharedMarginsReached(previous: before, current: snapshot) // no tick sees this last step (#6350)
    }

    /// #2511: switching the audio session to `playAndRecord` moves Bluetooth headphones to the hands-free profile, and
    /// that wait (about 1 s on AirPods in the owner's Diagnostics) froze the screen on every Margin's tap. When nothing
    /// is sounding (the tap paused the podcast, or nothing played), the switch runs off the main thread first and the
    /// recorder starts once it is done. Text read aloud is paused by the tap too, after its place is read (#2511). A
    /// source still playing after that (a generated summary or reply read aloud, or a pause that failed) keeps the old
    /// order, so it is never heard moving to the hands-free profile.
    private func recordingSessionPreparerForTap() -> RecordingSessionPreparing? {
        guard let engine, let preparer = engine.recordingSessionPreparer,
              !snapshot.status.isPlaybackActive, !snapshot.isRecording else { return nil }
        gate2CompactControls.recordingWillTakeAudioSession() // a live-speech activation still waiting must not follow the switch (#2967)
        return preparer
    }

    /// #2511: a Margin started from a compact control (headphone double press, Live Activity, widget, URL) switches the
    /// session off the main thread too, as the on-screen tap does. The owner's headphone start still froze for the
    /// switch on the main thread (2026-11-09). With the app in front and nothing sounding, the source is paused, the
    /// switch runs, and `begin` (the ordinary compact start) runs once it is done. Every other case runs `begin` now,
    /// in the order the start always had. A Cancel, or a newer request, while the switch runs makes `begin` stale: it
    /// then starts nothing, and whoever cancelled has already let the session and the source go.
    func startCompactMarginPreparingSession(request: CurrentRequest.Token, begin: @escaping @MainActor @Sendable () -> Void) {
        let situation = CompactMarginStartPolicy.Situation(
            appInForeground: !Gate2AppState.isInBackground(),
            marginVoiceInvolved: heldMarginVoice != nil || marginVoiceHeldForRecording != nil || playingImportedCommentary != nil
                || marginMomentConductor?.isPlayingVoice == true || ownMarginVoiceHasTransport,
            skimOrRecordingActive: snapshot.skimBridgeState != nil || snapshot.isRecording,
            recorderCanPrepare: engine?.recordingSessionPreparer != nil
        )
        guard CompactMarginStartPolicy.preparesSessionAhead(situation) else { return begin() }
        pauseSourceOnTap(requestedAt: Date())
        guard let preparer = recordingSessionPreparerForTap() else { return begin() } // something still sounds (a generated turn read aloud, or a pause that failed): the engine pauses it itself
        preparer.prepareRecordingSession { [weak self] in
            guard let self, marginCapture.isCurrentCompactRequest(request) else { return }
            begin()
            guard !snapshot.isRecording else { return }
            // The start returned without a recording (a guard, or the engine put the source back itself): let the
            // switched session go and play on a source the tap paused.
            abandonRecordingSessionPreparation()
            resumeSourcePausedOnTap()
        }
    }

    /// No recording is coming from a tap whose session switch may have run (#2511): let the session go, after the
    /// switch if it is still running, before anything else touches it.
    private func abandonRecordingSessionPreparation() {
        engine?.recordingSessionPreparer?.abandonRecordingSessionPreparation()
    }

    /// The Margin ended before the recorder was asked for (Cancel, or a start that failed): a podcast the tap
    /// paused plays on from where it stopped. Nothing to do when the tap paused nothing.
    private func resumeSourcePausedOnTap() {
        guard let engine, engine.isSourcePausedOnTap else { return }
        run { snapshot = try $0.abandonPendingInterjection() }
    }

    /// #783: Continue on the line before the microphone prompt goes on to iOS's request.
    func continueMicrophonePrimer() {
        guard let captureID = marginCapture.continuePrimer() else { return }
        requestMicrophoneThenRecord(requestedAt: Date(), captureID: captureID, fallsBackToWritten: true)
    }

    /// `fallsBackToWritten`: the listener has just answered iOS's first microphone prompt. A "Don't Allow" opens a
    /// written Margin at the same place instead of leaving them on an error (#2852). A permission denied earlier
    /// keeps the recovery card (Write instead, Open Settings).
    private func requestMicrophoneThenRecord(requestedAt: Date, captureID voiceCaptureRequestID: UUID, fallsBackToWritten: Bool = false) {
        microphoneAnswerHandling = Task {
            let granted = await requestMicrophonePermission()
            switch marginCapture.resolvePermission(for: voiceCaptureRequestID, granted: granted) {
            case .stale:
                return
            case .denied where fallsBackToWritten:
                // As when the listener switches to writing before the recording starts: no recording is coming, so a held
                // voice stays paused under the writing and plays on after it (#6777), and the pencil's rules apply.
                let held = heldMarginVoice
                marginVoiceHeldForRecording = nil
                keepHeldVoiceForWriting(held)
                beginWrittenMargin()
                if writtenMarginDraft != nil {
                    reportWarning("The microphone is off, so write your Margin instead. You can allow it later in Settings.")
                } else {
                    if marginCapture.voiceHeldForWriting != nil { playOnVoiceHeldForWriting() } else { resumeSourcePausedOnTap() }
                    settleCardHeldByCapture(answering: nil) // #6350
                }
            case .denied:
                resumeHeldMarginVoice(heldMarginVoice) // no recording will come of it: the Margin it paused plays on (#1672)
                settleCardHeldByCapture(answering: nil) // #6350
                reportFailure("Microphone access is required to record Margins. Enable microphone access in Settings and try again.")
            case .granted:
                startInterjectionRecording(requestedAt: requestedAt, captureID: voiceCaptureRequestID)
            }
        }
    }

    /// Returns once the newest microphone answer has been handled (a recording started, a written Margin opened, a
    /// denial shown, or a stale answer dropped), following requests that replace it. Production code never waits; tests do.
    func settleMicrophoneAnswer() async {
        while true {
            let handling = microphoneAnswerHandling
            await handling?.value
            if handling == microphoneAnswerHandling { return }
        }
    }

    private func startInterjectionRecording(requestedAt: Date, captureID: UUID) {
        guard marginCapture.claimStart(for: captureID) else { return }
        defer { marginCapture.releaseStart() }
        synchronizeStreamingSpeechAnchorIfNeeded()
        streamingSpeechQueue.pauseForInterjection()
        gate2CompactControls.recordingWillTakeAudioSession()
        run { engine in
            snapshot = try engine.beginInterjection(request: .tapped(at: requestedAt).replying(to: marginCapture.pendingReply?.link))
            if snapshot.isRecording {
                marginCapture.setPresentationContext(RecordingPresentationContext(
                    snapshot: snapshot,
                    startedAt: Date()
                ))
                let latencyMs = max(0, Int(Date().timeIntervalSince(requestedAt) * 1000))
                diagnostics["lastInterjectionRecordingStartLatencyMs"] = "\(latencyMs)"
                startJustHeardPeek()
            }
        }
        guard !snapshot.isRecording else { return }
        // The route and session switch of a start that failed, so an AirPlay or Bluetooth cause shows (#3633).
        if let engine { recordDeveloperDiagnostic("margin.capture.startFailed", engine.recordingCaptureDiagnostics()) }
        abandonRecordingSessionPreparation() // a start that failed before the recorder claimed the switch
        resumeSourcePausedOnTap() // a start that failed before the engine took over the pause
        // The request is over now, not at the `defer`: the card a failed start held is settled below, and a settle while
        // the request still reads as open leaves it up with no timer until the end (#6350 audit, finding 1).
        marginCapture.releaseStart()
        // Nothing was recorded, so it answered nothing: the card keeps its place and gets its timer back, whatever reply
        // was suggested. Settled here, before the clear below would settle it with that suggestion (desk, 9f330f6).
        settleCardHeldByCapture(answering: nil)
        clearRecordingPresentation()
        resumeHeldMarginVoice(heldMarginVoice) // no recording came of it: the Margin it paused plays on (#1672)
        streamingSpeechQueue.resumeAfterInterjection() // the recorder wouldn't start and the engine put the source back (#1034)
    }

    /// Add a Margin ignores taps while a save is under way and until the listening screen has been drawn and has
    /// stayed for `MarginRestartShield.window`, so the second tap of a double tap on Save can't start a new Margin (#148).
    var isMarginCaptureCoolingDown: Bool { marginCapture.isCoolingDown(at: Date()) }

    /// Publish acknowledgement before synchronous recorder/store finalization.
    /// The save and the draw of the listening screen that follows can outlast any timer started when the save
    /// returns, and the queued second tap arrives after the draw, so the shield waits for `listeningScreenAppeared`.
    func requestFinishInterjection() {
        requestFinish(endedByPhrase: false)
    }

    /// The spoken "stop margin" ended this Margin (#3940). It finishes the way a tap on Save does, and the save marks
    /// the Margin so its transcription cuts the phrase out (PR 4). A tap, the Lock Screen and a headset press use
    /// `requestFinishInterjection()`, which never marks a Margin.
    func requestFinishInterjectionFromPhrase() {
        requestFinish(endedByPhrase: true)
    }

    private func requestFinish(endedByPhrase: Bool) {
        guard snapshot.isRecording, marginCapture.requestFinish() else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard let self else { return }
            self.hangTelemetry.labels.scoped("marginSaveFinish") {
                self.finishInterjection(endedByPhrase: endedByPhrase)
                self.marginCapture.finalizeFinish(at: Date(), stillRecording: self.snapshot.isRecording)
            }
        }
    }

    /// The recording screen has gone and the screen behind it is on screen again: the shield's window starts now.
    func listeningScreenAppeared() {
        marginCapture.screenAppeared(at: Date())
    }

    /// The tap on Save and every other route that hands this method over by name (`action: model.finishInterjection`).
    func finishInterjection() {
        finishInterjection(endedByPhrase: false)
    }

    /// `endedByPhrase` is true only on the spoken phrase's own finish (#3940). It has no default so that no route can
    /// mark a Margin by leaving it out.
    func finishInterjection(endedByPhrase: Bool) {
        guard snapshot.isRecording, let verdict = verdictForSavingRecording() else { return }
        let held = heldMarginVoice // a Margin recorded over a voice leaves the source paused for it to play on (#1672)
        let keptPlace = catchUpPlaceToKeepThroughASave() // a catch-up run's place: the source stays paused and Play gives it back (#5238)
        let labels = hangTelemetry.labels
        let hadSavedBefore = isOnboardingStepComplete(.firstInterjection) // read before this save marks it (#4713)
        var saved: Interjection?, willPlayBack = false
        run { engine in
            defer { labels.scoped("marginSave.signal") { recordSpokenMarginSavedBeforeFailure(engine.lastStoredMargin) } }
            snapshot = try engine.finishInterjection(audioRef: nil, resumesSource: held == nil && keptPlace == nil)
            saved = engine.lastStoredMargin // with its own session: a week thought is filed on its source's (#6409)
            willPlayBack = hearItLandWillPlayBack(hadSavedMarginBefore: hadSavedBefore, heldVoice: held != nil, saved: saved)
            if held?.kind == .own { noteMarginRecordedOverHeldOwnMargin(saved) }
            // The item detail is read off the main thread, as Pause does (#2102): the read costs most of a second on
            // a long item, and every Margin save waited for it (#2967). The new Margin shows when the read lands.
            refreshSelectedItemInBackground()
            labels.scoped("marginSave.onboarding") { recordSavedInterjectionForOnboarding() }
            labels.scoped("marginSave.transcription") { transcribeAndRecordSavedSpokenMargin(endedByPhrase: endedByPhrase, hearItLandWillRun: willPlayBack) }
            labels.scoped("marginSave.report") { reportMarginSaved(verdict, playsBack: willPlayBack, expectsResume: held == nil && keptPlace == nil) }
            recordLandmarkClipsForNewestMargin() // #6017
        }
        if !snapshot.isRecording {
            if saved != nil { MarginWayTipController.shared.marginSaved(hadSavedBefore: hadSavedBefore) } // #6809
            clearRecordingPresentation()
            refreshMarginRowsInBackground(forItem: snapshot.itemId)
            resumeHeldMarginVoice(held)
            keepCatchUpPlaceAfterASave(keptPlace)
        }
        streamingSpeechQueue.resumeAfterInterjection()
        hearItLandAfterSpokenSave(willPlayBack: willPlayBack, saved: saved) // after every resume (#4713)
    }

    func recordSavedInterjectionForOnboarding() {
        changeOnboardingProgress { $0.firstInterjectionSaved() }
    }

    private static let tapPlayNews = "Playback is paused; tap Play to continue."

    /// A recording or written Margin was closed expecting the item to play on, and it is paused instead: the player
    /// refused, as it can from the Lock Screen (#2183). The engine ends the capture either way (#7200).
    private var isLeftPaused: Bool { !snapshot.isRecording && snapshot.status == .paused && snapshot.phase != .finished }

    func warnIfCancelLeftPaused() {
        if isLeftPaused { reportWarning("Cancelled Margin. \(Self.tapPlayNews)") }
    }

    /// The report for a recording closed from the Lock Screen, a Live Activity or a widget.
    func reportCompactCaptureClose(_ command: CompactControlCommand, verdict: MarginCaptureSupervisor.SaveVerdict) {
        if command == .finishInterjection { reportMarginSaved(verdict, expectsResume: true) }
        if command == .cancelInterjection { warnIfCancelLeftPaused() }
    }

    func cancelInterjection() { cancelInterjection(feeling: .ended) }

    /// `feeling` is the one tap the cancel makes: a plain cancel ends softly, a discarded empty recording warns.
    func cancelInterjection(feeling: HapticKind) {
        let held = heldMarginVoice
        if isRequestingRecordingPermission && !snapshot.isRecording {
            marginCapture.abandonVoiceRequest()
            abandonRecordingSessionPreparation()
            resumeSourcePausedOnTap()
            resumeHeldMarginVoice(held)
            settleCardHeldByCapture(answering: nil) // nothing was recorded: a card it held plays or goes as it would have (#6350)
            return
        }
        recordFinalCaptureDiagnostics("cancelled")
        let resumes = held == nil && !catchUpPlaceIsWaiting
        run { engine in
            snapshot = try engine.cancelInterjection(resumesSource: resumes)
            refreshSelectedItemInBackground()
            AppHaptics.play(feeling)
            reportSuccess("Cancelled Margin.")
            if resumes { warnIfCancelLeftPaused() } // #7200
        }
        if !snapshot.isRecording {
            clearRecordingPresentation()
            resumeHeldMarginVoice(held)
        }
        streamingSpeechQueue.resumeAfterInterjection()
    }

    func beginWrittenMargin() { beginWrittenMargin(answering: nil) }

    /// A written Margin that answers a shared one when `reply` is set (#473).
    func beginWrittenMargin(answering explicitReply: MarginReplyDraft?) {
        beginWrittenMargin(answering: explicitReply, entry: .onScreen)
    }

    /// `entry`: `.handsFree` for Siri and Shortcuts, which never move the screen or cut a voice off (#6414). A voice held
    /// here plays on when the written Margin is saved or cancelled (`WrittenMarginStartPolicy`).
    func beginWrittenMargin(answering explicitReply: MarginReplyDraft?, entry: WrittenMarginStartPolicy.Entry) {
        var reply = explicitReply ?? sharedMarginThisMarginAnswers() // heard over it or just before (#473)
        guard !recordingNavigationIsLocked, !isMarginCaptureCoolingDown else { return } // the pencil sits beside Add a Margin (#148)
        // After the shield above, so the second tap of a double-tapped Save, landing on the pencil as her voice resumes,
        // still does nothing (audit on 604a142).
        // A friend's voice Add a Margin held, switched to writing (#6777), stays where it is: the written Margin opens at its
        // place (the hand-off moved the source there) and answers it, and the voice plays on after.
        var heldVoiceHere = false
        switch WrittenMarginStartPolicy.plan(entry: entry, sounding: writtenMarginSounding, replyAlreadyChosen: explicitReply != nil,
                                             voiceKeptForWriting: marginCapture.voiceHeldForWriting != nil) {
        case .writeAtSource:
            break
        case .replyOnScreen:
            // Writing during a friend's Margin answers it (#6157), by the Reply path: the source moves to the Margin's
            // place, the voice stops, and the written Margin opens as a reply there. That path calls back here with the
            // voice stopped, so this runs once.
            guard let playing = playingImportedCommentary else { return }
            return replyToSharedMargin(playing.interjection, in: playing.layer, inWriting: true)
        case .holdVoiceAndReply:
            // Siri or a Shortcut (#6414): her voice is paused and held as for a spoken Margin over her (#1672), the
            // source moves to her place, and the reply is written there. The screen stays where it was. The held voice is
            // then kept for after the writing, so Save and Cancel play it on (#6777).
            guard let playing = playingImportedCommentary else { return }
            let answering = MarginReplyDraft(parent: playing.interjection, in: playing.layer)
            guard handOffPlayingMarginToRecording() else { return } // the move failed: her voice plays on, nothing is written
            let held = heldMarginVoice
            marginVoiceHeldForRecording = nil // no recording is coming
            keepHeldVoiceForWriting(held)
            heldVoiceHere = marginCapture.voiceHeldForWriting != nil
            reply = answering ?? reply
        case .refuse(.returnToSource):
            reportFailure("Return to the source before writing a Margin.")
            return
        case .refuse(.sourceNotInLibrary): // the Reply path's own words, so both entries refuse alike
            reportFailure("The source for this shared Margin isn't in your Library.")
            return
        case .refuse(.noPlaceForReply):
            reportFailure("This shared Margin has no position in your copy, so a reply can't be placed.")
            return
        }
        do {
            let store = try requireStore()
            if engine == nil { installEngine(try makeEngine(store: store)) }
            guard let engine else { return }
            synchronizeStreamingSpeechAnchorIfNeeded()
            streamingSpeechQueue.pauseForInterjection()
            let capture = try engine.beginWrittenInterjection(replyTo: reply?.link)
            lastError = nil
            marginCapture.clearPermissionDenied()
            snapshot = engine.snapshot
            marginCapture.openDraft(makeWrittenMarginDraft(for: capture, store: store, replyChoice: MarginReplyChoice(suggested: reply)))
            holdPendingCardForCapture() // #6350
            noteCatchUp(.recordingStarted) // a written Margin puts the caught-up card away, as a spoken one does (#4785)
            clearRecordingPresentation()
        } catch {
            streamingSpeechQueue.resumeAfterInterjection()
            if heldVoiceHere { playOnVoiceHeldForWriting() } // no draft will open to play it on (#6414)
            reportFailure(error, context: "Written Margin could not start")
        }
    }

    /// The draft the written Margin screen opens with, for a capture the engine has locked to its place.
    func makeWrittenMarginDraft(for capture: WrittenInterjectionCapture, store: SQLiteSessionStore, replyChoice: MarginReplyChoice) -> WrittenMarginDraft {
        WrittenMarginDraft(
            capture: capture,
            text: "",
            itemTitle: (try? store.loadItemSummary(id: capture.itemId))?.title ?? "Current",
            targetDescription: capture.targetType == .item ? "Source" : (capture.targetType == .assistantTurn ? "Assistant response" : "Margin summary"),
            progressPercent: capture.roughPercent,
            replyChoice: replyChoice
        )
    }

    /// #1669: Write instead, while a Margin is recording. What was recorded is dropped (the listener confirmed that
    /// first when there was something worth keeping) and the written Margin opens at the place the recording was
    /// locked to, answering the same shared Margin. A voice the recording held stays where it is, plays on after the written
    /// Margin, and the source stays paused under it, as when the listener switches before the recording starts.
    func switchRecordingToWrittenMargin() {
        guard snapshot.isRecording, !isFinishingInterjection, let engine else { return }
        let replyChoice = marginCapture.replyChoice
        let held = heldMarginVoice
        recordFinalCaptureDiagnostics("switched_to_written")
        do {
            let store = try requireStore()
            let capture = try engine.switchRecordingToWrittenInterjection(resumesSource: held == nil && !catchUpPlaceIsWaiting)
            snapshot = engine.snapshot // the screen leaves the recording, and the capture watch ends with it
            lastError = nil
            marginCapture.clearPermissionDenied()
            marginCapture.openDraft(makeWrittenMarginDraft(for: capture, store: store, replyChoice: replyChoice))
            clearRecordingPresentation()
            marginVoiceHeldForRecording = nil // no recording is coming: the writing keeps the voice (#6777)
            keepHeldVoiceForWriting(held) // a held voice plays on after the written Margin, not lost (#6777)
            if !capture.wasPlaying { streamingSpeechQueue.resumeAfterInterjection() } // a finished source has no Save to resume it
        } catch {
            reportFailure(error, context: "Couldn't switch to writing")
        }
    }

    func updateWrittenMarginText(_ text: String) {
        guard writtenMarginDraft != nil else { return }
        marginCapture.setDraftText(text)
        journalWrittenMarginText()
    }

    func switchPendingVoiceCaptureToWrittenMargin() {
        guard isRequestingRecordingPermission, !snapshot.isRecording else { return }
        let replyChoice = marginCapture.replyChoice // the abandon below resets it; a "Stop replying" made here must stay (#6350)
        marginCapture.abandonVoiceRequest()
        abandonRecordingSessionPreparation()
        let held = heldMarginVoice
        marginVoiceHeldForRecording = nil // no recording is coming: the writing keeps the voice (#6777)
        keepHeldVoiceForWriting(held) // a held voice stays paused under the writing and plays on after it (#6777)
        beginWrittenMargin()
        if replyChoice.isIndependent, let draft = writtenMarginDraft, !draft.replyChoice.isIndependent,
           draft.replyChoice.suggested == replyChoice.suggested {
            toggleReplyOfCurrentMargin()
        }
        if writtenMarginDraft == nil { // the pencil refused: nothing else will put the source back, or the held voice
            if marginCapture.voiceHeldForWriting != nil { playOnVoiceHeldForWriting() } else { resumeSourcePausedOnTap() }
        }
    }

    func saveWrittenMargin(text: String) {
        guard let draft = writtenMarginDraft, let engine else { return }
        let hadSavedBefore = isOnboardingStepComplete(.firstInterjection) // read before this save marks it (#6809)
        do {
            handItemReturnToHeldVoice(engine) // before the save plays the item under a friend's held voice (#6777)
            let handedResume = engine.writtenCaptureWasHandedAResume
            snapshot = try engine.saveWrittenInterjection(captureId: draft.capture.id, text: text, asksForSourceWords: true)
            listeningSignals.writtenMargin(itemId: draft.capture.itemId, text: text)
            marginCapture.closeDraft()
            clearWrittenMarginJournal(captureId: draft.capture.id)
            if draft.priorWasPlaying { streamingSpeechQueue.resumeAfterInterjection() }
            // A written Margin on audio with no words cached asks for them, as a spoken one does (#6854).
            if let made = engine.lastSavedWrittenInterjection, made.keepsSourceWords == true,
               !scheduleSourceWindowContextIfNeeded(for: made) {
                // Nothing can cut words from this kind of source: say so rather than wait for good.
                run { snapshot = try $0.sourceWindowContextUnavailable(interjectionId: made.id, sessionId: made.sessionId) }
            }
            refreshSelectedItemInBackground()
            refreshMarginRowsInBackground(forItem: draft.capture.itemId)
            recordLandmarkClipsForNewestMargin() // #6017
            settleCardHeldByCapture(answering: draft.reply?.link) // #6350
            let overHeldVoice = marginCapture.voiceHeldForWriting != nil // read before the next line lets it go
            playOnVoiceHeldForWriting() // #6777, #6414
            hearItLandAfterWrittenSave(itemId: draft.capture.itemId, atMs: draft.capture.anchor.mediaTimeMs, overHeldVoice: overHeldVoice) // card + "first Margin heard" (#4713, #4711)
            // After the card: it reads "had saved before" first, as the spoken save does (#4713). A written save is a first
            // Margin too, so the first-Margin prompt and its ring end with it (#6338).
            recordSavedInterjectionForOnboarding()
            MarginWayTipController.shared.marginSaved(hadSavedBefore: hadSavedBefore) // #6809
            if draft.priorWasPlaying && snapshot.status == .paused {
                AppHaptics.play(.warning)
                reportWarning("Margin saved. Playback is paused; tap Play to continue.", savesMargin: true)
            } else {
                AppHaptics.play(.saved)
                // The saved card already says "Your Margin is saved" when it is on screen: no second line on top (#5554).
                if !savedCardIsOnScreen { reportConfirmation("Written Margin saved.", savesMargin: true) }
            }
            // The Save's own try was refused: the usual retries and Retry banner (#6913).
            if handedResume && snapshot.status == .paused { resumePlayback(returningFromMargin: true) }
        } catch {
            marginCapture.setDraftText(text)
            reportFailure(error, context: "Written Margin could not be saved")
        }
    }

    func cancelWrittenMargin() {
        guard let draft = writtenMarginDraft, let engine else { return }
        do {
            handItemReturnToHeldVoice(engine) // #6777, as for Save
            let handedResume = engine.writtenCaptureWasHandedAResume
            snapshot = try engine.cancelWrittenInterjection(captureId: draft.capture.id)
            marginCapture.closeDraft()
            if (draft.priorWasPlaying || handedResume) && marginCapture.voiceHeldForWriting == nil { warnIfCancelLeftPaused() } // #7200
            settleCardHeldByCapture(answering: draft.reply?.link) // #6350
            playOnVoiceHeldForWriting() // #6777
            clearWrittenMarginJournal(captureId: draft.capture.id)
            if draft.priorWasPlaying { streamingSpeechQueue.resumeAfterInterjection() }
            refreshSelectedItemInBackground()
        } catch {
            reportFailure(error, context: "Written Margin could not be cancelled")
        }
    }
}

extension MarginCaptureSupervisor.Health {
    /// What the Live Activity and Dynamic Island say about the microphone.
    var liveActivityMicrophone: Gate2LiveActivityMicrophone {
        switch self {
        case .starting: .starting
        case .capturing: .capturing
        case .notCapturing: .stopped
        }
    }
}

/// What the recording screen's hint line says about listening for the end phrase (#3940). A holder of its own, not a
/// stored property of `Gate1AppModel` (a hot file at its ceiling); the recording screen watches it directly.
@MainActor
final class MarginEndPhraseStatus: ObservableObject {
    static let shared = MarginEndPhraseStatus()
    @Published private(set) var hint: MarginEndPhraseHint = .none

    func set(_ hint: MarginEndPhraseHint) {
        if self.hint != hint { self.hint = hint }
    }
}

/// Listens for "stop margin" while a spoken Margin records (#3940, PR 3 of the Design), and ends the Margin when it is
/// said: an `AVAudioEngine` input tap runs beside the recorder and feeds the on-device recogniser, on this iPhone only.
///
/// Nothing here ends a Margin but the phrase (`MarginEndPhraseDecider`): not quiet, not a timer. Listening that is off
/// or fails leaves the recording exactly as it was. It never asks for Speech Recognition permission: that question is
/// asked where it is asked today, at the first transcription after a save, and the next Margin listens (a prompt while
/// the microphone is live is the #2966 trap). It keeps one listener at a time and lets the last one go before the next.
@MainActor
final class MarginEndPhraseCoordinator {
    static let shared = MarginEndPhraseCoordinator()

    private var listener: MarginEndPhraseListener?
    /// Which Margin a signal belongs to: a listener still finishing (it waits up to 3 s for the recogniser) signals
    /// after the next Margin began, and that is nobody's now.
    private var run = 0

    func begin(
        finish: @escaping @MainActor () -> Void,
        record: @escaping @MainActor (String, [String: String]) -> Void
    ) {
        end()
        run += 1
        let thisRun = run
        let availability = MarginEndPhraseAvailability.decide(
            isSwitchedOn: MarginEndPhraseAvailability.isSwitchedOn(
                stored: UserDefaults.standard.object(forKey: MarginEndPhraseAvailability.storageKey) as? Bool
            ),
            speech: SpeechRecognitionAccess.state,
            languageCode: Locale.current.language.languageCode?.identifier,
            thermalIsSeriousOrWorse: ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        )
        guard case .available = availability else {
            if case .off(let reason) = availability {
                record("margin.endPhrase.off", ["reason": reason.rawValue, "run": String(thisRun)])
            }
            return
        }
        let listener = MarginEndPhraseListener(
            makeSession: { SpeechLiveInputSession(isAuthorized: { SpeechRecognitionAccess.isAuthorized }) },
            onSignal: { signal in
                Task { @MainActor in
                    MarginEndPhraseCoordinator.shared.handle(signal, run: thisRun, finish: finish, record: record)
                }
            },
            onEvent: { kind, fields in
                Task { @MainActor in
                    guard MarginEndPhraseCoordinator.shared.run == thisRun else { return }
                    record(kind, fields.merging(["run": String(thisRun)]) { $1 })
                }
            }
        )
        self.listener = listener
        Task.detached { await listener.start() } // the listener runs off the main thread
    }

    /// Safe on a recording that never started and when called twice: the listener is single use and stops once.
    func end() {
        MarginEndPhraseStatus.shared.set(.none)
        guard let listener else { return }
        self.listener = nil
        Task.detached { await listener.stop() } // a stop that beats its start is fine: it then never starts
    }

    private func handle(
        _ signal: MarginEndPhraseListener.Signal,
        run signalRun: Int,
        finish: @MainActor () -> Void,
        record: @MainActor (String, [String: String]) -> Void
    ) {
        guard signalRun == run, listener != nil else { return } // an older Margin's listener, or one already let go
        switch signal {
        case .hint(let hint):
            MarginEndPhraseStatus.shared.set(hint)
        case .end:
            // "Finishing…" is over: the screen's own "Saving Margin…" takes its place, and the phrase is spent for this Margin.
            MarginEndPhraseStatus.shared.set(.none)
            finish() // the way a tap on Save finishes: the save guard turns a second ask into nothing
        case .couldNotStart(let reason):
            MarginEndPhraseStatus.shared.set(.none)
            record("margin.endPhrase.unavailable", ["reason": reason, "run": String(signalRun)])
            // A missing permission or model is "off", as before the feature; a failure the listener can't see needs a sound.
            if !Self.isQuietReason(reason) { MarginOutcomeCuePlayer.shared.play(.couldNotStart) { _ in } }
        case .stoppedMidMargin:
            MarginEndPhraseStatus.shared.set(.none)
            record("margin.endPhrase.unavailable", ["reason": "stopped_mid_margin", "run": String(signalRun)])
            MarginOutcomeCuePlayer.shared.play(.couldNotStart) { _ in } // the Design's one signal; it never waits on the main actor
        }
    }

    /// Why listening could not start for a reason the listener already knows or can't act on now.
    nonisolated static func isQuietReason(_ reason: String) -> Bool {
        ["speech_not_authorized", "model_not_installed", "locale_unsupported", "transcriber_unavailable"]
            .contains { reason == $0 || reason.hasPrefix($0 + ":") }
    }
}

extension Gate1AppModel {
    func beginMarginEndPhraseListening() {
        MarginEndPhraseCoordinator.shared.begin(
            finish: { [weak self] in self?.requestFinishInterjectionFromPhrase() },
            record: { [weak self] kind, fields in self?.recordDeveloperDiagnostic(kind, fields) }
        )
    }

    func endMarginEndPhraseListening() {
        MarginEndPhraseCoordinator.shared.end()
    }
}
