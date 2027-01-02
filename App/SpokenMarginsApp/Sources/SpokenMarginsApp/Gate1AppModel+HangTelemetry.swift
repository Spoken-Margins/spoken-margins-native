import Darwin
import Foundation
import SessionKit

/// The model's side of `HangTelemetry` (#2099).
extension Gate1AppModel {
    /// Called when the app comes to the front: starts the probe the first time, and puts it at its in-front pace.
    func startHangTelemetry() {
        guard !Self.isRunningUnitTests else { return }
        defer { hangTelemetry.setForeground(true) }
        recordStuckMainThreadReports()
        hangTelemetry.hangObserver = { LaunchRecorder.shared?.noteHang($0) } // a launch's first minute (#3752)
        let stuckLog = Self.stuckMainThreadLog
        let mainThread = MainThreadHandle()
        MainRunLoopPhaseObserver.install(labels: hangTelemetry.labels) // a hang no label covers names its phase (#5741)
        hangTelemetry.start(
            record: { [weak self] kind, fields in self?.recordDeveloperDiagnostic(kind, fields) },
            context: { [weak self] in
                guard let self else { return [:] }
                return ["screen": String(describing: self.screen), "status": self.snapshot.status.rawValue]
            },
            // A stall still going on (#5611): its frames are read and written from the probe's queue, since the main
            // thread may never answer again. The next return to the front moves them into the event log.
            onStuck: { stuck in
                guard let stuckLog else { return }
                stuckLog.append(StuckMainThreadReport(
                    waitedMs: stuck.waitedMs, operation: stuck.operation, report: stuck.report,
                    frames: MainThreadStackSampler.sample(mainThread.thread, maxFrames: 64)))
            },
            // A hang no code label names carries the frames it was in, read once while it lasts (#5741). Deep: a start
            // hang's stack runs 64 frames and more in SwiftUI and the Swift runtime before it reaches the app's own.
            stackSampler: { MainThreadStackSampler.sample(mainThread.thread, maxFrames: 256) },
            // The same on every tick of a stall, counted: one stack is one instant of a start made of many parts (#5741).
            // Deeper, so the app's innermost frame is reached under SwiftUI's longest runs (320 frames measured).
            profileSampler: { MainThreadStackSampler.sample(mainThread.thread, maxFrames: 512) }
        )
    }

    /// Where a stuck main thread's frames wait for the event log (#5611); nil in unit tests.
    static let stuckMainThreadLog: StuckMainThreadLog? = isRunningUnitTests ? nil
        : FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            .map { StuckMainThreadLog(fileURL: $0.appendingPathComponent("DeveloperDiagnostics/stuck-main-thread.json")) }

    /// One `main.stuck` record per waiting report, from this run or one the watchdog ended (#5611). The file is read off
    /// the main thread; the records are written back on it.
    func recordStuckMainThreadReports() {
        guard let log = Self.stuckMainThreadLog else { return }
        Task.detached(priority: .utility) { [weak self] in
            let reports = log.takeAll()
            guard !reports.isEmpty else { return }
            await MainActor.run {
                for report in reports { self?.recordDeveloperDiagnostic("main.stuck", report.fields) }
            }
        }
    }

    /// What the Play/Pause button shows, so a tap on a pending start reads as the cancel it is (#2098).
    var playPauseFace: PlayPauseFace {
        // The branches of `playPause()` that take the tap before the source does.
        let tapReachesTheSource = playingImportedCommentary == nil
            && marginMomentConductor?.isPlayingVoice != true
            && !ownMarginVoiceHasTransport
            && snapshot.skimBridgeState == nil
            && snapshot.phase != .finished
        return PlayPauseFace(status: snapshot.status, isPlaying: activePlaybackIsPlaying, tapReachesTheSource: tapReachesTheSource)
    }

    /// The Play/Pause button on the mini player and the full player. It logs the tap like the Lock Screen
    /// and compact commands do (`origin: app_ui`), then does what the button did before.
    func playPauseTapped() {
        recordDeveloperDiagnostic("transport.request", [
            "command": CompactControlCommand.togglePlayPause.rawValue, "origin": "app_ui",
            "mediaTimeMs": String(snapshot.currentMediaTimeMs ?? -1),
            "requestedMediaTimeMs": "-1"
        ])
        hangTelemetry.noteTap(command: CompactControlCommand.togglePlayPause.rawValue, status: snapshot.status.rawValue)
        // The recording screen is what the listener sees then, and it hides banners, so the refusal is logged instead.
        if marginVoiceIsHeldForRecording {
            recordDeveloperDiagnostic("transport.refused", ["command": CompactControlCommand.togglePlayPause.rawValue, "reason": "margin_recording"])
        }
        noteCatchUp(.play) // Play after a catch-up run puts the caught-up card away (#4785)
        hangTelemetry.labels.scoped("playPauseTapped") { playPause() }
    }

    /// The pill's play button on a finished item, which starts the item again.
    func finishedPlayTapped(id: String) {
        recordDeveloperDiagnostic("transport.request", [
            "command": "restartFinished", "origin": "app_ui",
            "mediaTimeMs": String(snapshot.currentMediaTimeMs ?? -1), "requestedMediaTimeMs": "-1"
        ])
        hangTelemetry.noteTap(command: "restartFinished", status: snapshot.status.rawValue)
        startNewSession(id: id)
    }

    /// Called when the playback status changes: closes the wait of a tap that caused it.
    func recordTapAnswer(previous: SessionSnapshot) {
        guard previous.status != snapshot.status,
              let answer = hangTelemetry.statusChanged(to: snapshot.status.rawValue) else { return }
        recordDeveloperDiagnostic(TapToStateTracker.eventKind, answer)
    }

    /// The outcome of the mini player's X, the moment it is decided. The tap itself is logged as
    /// `miniPlayer.close`; a late or refused close looks the same as an accepted one without this.
    func recordMiniPlayerCloseOutcome(_ outcome: String) {
        recordDeveloperDiagnostic("miniPlayer.close.outcome", ["outcome": outcome])
        if outcome == "accepted" { hangTelemetry.closeTapped() }
    }

    // MARK: Snapshot changes

    /// What follows a change of the playback snapshot. `snapshot`'s `didSet` calls it under the `snapshotChanged`
    /// label, and each step that can wait has its own, so a hang in a tap or an audio callback names the step
    /// instead of reading `none` (#2967).
    func snapshotDidChange(from oldValue: SessionSnapshot) {
        let labels = hangTelemetry.labels
        labels.scoped("snapshot.playbackEvents") { recordPlaybackEventState(previous: oldValue) }
        if oldValue.sessionId != snapshot.sessionId {
            resumeDeferredPodcastPlacements()
            streamedPodcastLandmarks.sessionChanged(itemId: snapshot.itemId, sessionId: snapshot.sessionId) // #6017
            mixSessionChanged() // a session's Mix choice ends with it (#6326)
            sleepTimerFade.sourceHold.note(.sessionChanged(to: snapshot.sessionId)) // another item or session isn't held (#6391)
        }
        if oldValue.sessionId != snapshot.sessionId || oldValue.itemId != snapshot.itemId {
            NowPlayingArtworkFeeder.shared.playingItemChanged(activePlaybackItemId, coordinator: followedSourceCoordinator) // the card's picture (#3864)
        }
        if oldValue.itemId != snapshot.itemId { lineUpUntimedTranscriptIfNeeded(itemId: snapshot.itemId) } // any way it started (#6800)
        if snapshot.status.isPlaybackActive, !oldValue.status.isPlaybackActive || oldValue.itemId != snapshot.itemId,
           let itemId = snapshot.itemId, let store {
            resumeSubstackFeedTranscript(itemId: itemId, store: store) // only once it plays: a restored session asks nothing (#6856)
        }
        compactBeginContext.snapshotChanged(from: oldValue, to: snapshot, at: Date())
        labels.scoped("snapshot.captureWatch") {
            if oldValue.isRecording, !snapshot.isRecording {
                endCaptureWatch()
                endMarginEndPhraseListening() // every way a recording ends, not only the ones that clear its screen (#3940)
            }
            if !oldValue.isRecording, snapshot.isRecording {
                sleepTimerFade.sourceHold.note(.listener(.startedMargin)) // a recording is the listener's own act (#6391)
                startCaptureWatch()
                beginMarginEndPhraseListening() // every way a recording starts (in-app, Lock Screen, headset, Live Activity), as the end above (#3940)
            }
        }
        labels.scoped("snapshot.speechResume") { settleSpeechInterruptionResume() }
        labels.scoped("snapshot.cantPlayListening") {
            let friendMarginsTookIt = hearFriendMarginsIfStartFailed(from: oldValue) // the episode can't play: a friend's Margins don't need it (#3392)
            noteStartGaveUp(from: oldValue, friendMarginsTookIt: friendMarginsTookIt) // otherwise the listener is told, with a Retry (#5905)
        }
        labels.scoped("snapshot.listeningSignals") {
            listeningSignals.snapshotChanged(from: oldValue, to: snapshot); playQueueSnapshotChanged(from: oldValue, to: snapshot)
            PlayerRunController.note(snapshot, in: self) // where our player was, for a Watch Margin taken now (#2542)
        }
        labels.scoped("snapshot.voiceNotice") { updateNarrationVoiceNotice() }
        labels.scoped("snapshot.quietListen") { noteQuietListenSnapshot(from: oldValue) } // a scrub to the end ends a quiet listen (#5689)
        if playingImportedCommentary != nil,
           oldValue.sessionId != snapshot.sessionId || oldValue.itemId != snapshot.itemId
            || oldValue.targetId != snapshot.targetId || snapshot.status.isPlaybackActive {
            labels.scoped("snapshot.stopSharedMargin") { stopImportedCommentaryPlayback(resumeSource: false) }
        }
        if snapshot.status.isPlaybackActive {
            releaseOwnMarginReturn(); libraryAudioLoop.renderPolicy.noteListenerEngaged()
            sleepTimerFade.sourceHold.note(.sourcePlayed) // the listener took the source back after a sleep timer ended
            // The source is playing, so nothing is owed: a retry still waiting must not start it again after a Play and a
            // Pause in the same place, which the retry's own position check can't tell from "never touched" (#4110).
            Self.marginReturnResume.cancel()
        }
        if let status = snapshot.preparedTextAudioStatus, status != preparedTextAudioStatus { preparedTextAudioStatus = status } // an equal write still publishes
        if let snapshotSourceTranscriptStatus = snapshot.sourceTranscriptStatus, snapshotSourceTranscriptStatus != sourceTranscriptStatus,
           !(sourceTranscriptStatus == "transcribing" && snapshotSourceTranscriptStatus == "not_started") {
            sourceTranscriptStatus = snapshotSourceTranscriptStatus
        }
        if oldValue.status.isPlaybackActive != snapshot.status.isPlaybackActive || oldValue.itemId != snapshot.itemId {
            if !canPrepareLibraryAudio {
                libraryAudioLoop.cancelOnly()
            } else {
                labels.scoped("snapshot.audioPreparation") { startForegroundAudioPreparationIfNeeded() }
            }
        }
        labels.scoped("snapshot.progressTicker") { reconcilePlaybackProgressTicker() }
        labels.scoped("snapshot.narrationProtection") { reconcileNarrationStartupProtection() }
        recordEndedPlaybackWait()
        labels.scoped("snapshot.skimAvailability") { updateSkimAvailability(refreshResources: false) }
        updateGate2CompactState()
    }

    /// `engine.run:finishInterjection` for `finishInterjection()`. A stack label holds 40 characters.
    nonisolated static func engineRunLabel(caller: StaticString) -> String {
        let name = "\(caller)".prefix { $0 != "(" }
        return name.isEmpty ? "engine.run" : String("engine.run:\(name)".prefix(40))
    }
}
