import Foundation
import SessionKit
import SessionKitPersistence

/// The model's face to `SkimBridgeController` (#954): the names views, tests and the other extensions call,
/// each forwarding to the controller, and the host the controller asks the model for.
extension Gate1AppModel {
    /// A text item read aloud (#1471). Skim's positions on it are character offsets, so no time is ever shown for one.
    var isTextReadingSnapshot: Bool { snapshot.targetType == TargetType.itemTextTTS.rawValue }

    /// The times the controls show ("Skim to 18:42", here and on the Lock Screen). A text item has none: its
    /// destinations are character offsets, and the controls say "Skim Forward" and "Skim Back" (#1471).
    var skimForwardDestinationMs: Int? { isTextReadingSnapshot ? nil : skimBridge.forwardDestinationMs }

    var skimBackwardDestinationMs: Int? { isTextReadingSnapshot ? nil : skimBridge.backwardDestinationMs }

    var skimForwardTitle: String { PlaybackQualityPresentation.skimTitle(destinationMs: skimForwardDestinationMs, backward: false) }

    var skimBackwardTitle: String { PlaybackQualityPresentation.skimTitle(destinationMs: skimBackwardDestinationMs, backward: true) }

    #if DEBUG
    var skimAudioTransportRate: Float? { skimBridge.audioTransportRate }

    var skimResourceLoadCount: Int { skimBridge.resourceLoadCount }

    /// Returns once Skim's map and asset read has landed, which a refresh no longer waits for (#2943).
    func settleSkimResources() async { await skimBridge.settleResources() }

    func refreshSkimAvailabilityForTesting() { updateSkimAvailability() }
    #endif

    func updateSkimAvailability(refreshResources: Bool = true) {
        skimBridge.updateAvailability(refreshResources: refreshResources)
    }

    func resolvedSkimPlaybackPlan(
        direction: SkimDirection,
        at recipientMediaTimeMs: Int
    ) -> ResolvedSkimPlaybackPlan? {
        skimBridge.resolvedPlan(direction: direction, at: recipientMediaTimeMs)
    }

    func skimForward() {
        noteCatchUp(.scrub) // Skim puts the caught-up card away (#4785)
        // A press during a summary completes it, and it plays on as it would have; a sleep timer's hold ends (#6391).
        sleepTimerFade.sourceHold.note(.listener(.command(.skimForward, pausesPlayback: false)))
        skimBridge.perform(direction: .forward)
    }

    func skimBackward() {
        noteCatchUp(.scrub)
        sleepTimerFade.sourceHold.note(.listener(.command(.skimBackward, pausesPlayback: false)))
        skimBridge.perform(direction: .backward)
    }

    func startSkimBridge(_ plan: ResolvedSkimPlaybackPlan, continueAfterSummary: Bool = false) {
        skimBridge.start(plan, continueAfterSummary: continueAfterSummary)
    }

    func completeSkimBridge() {
        skimBridge.complete()
    }

    func setSkimBridgePaused(_ paused: Bool) {
        if !paused { sleepTimerFade.sourceHold.note(.listener(.resumedVoice)) } // a paused summary played on is the listener's (#6391)
        skimBridge.setPaused(paused)
    }

    func returnFromSkim() {
        cancelSkimBridge(restoringOrigin: true, resumeSource: true)
    }

    func cancelSkimBridge(restoringOrigin: Bool, resumeSource: Bool) {
        skimBridge.cancel(restoringOrigin: restoringOrigin, resumeSource: resumeSource)
    }

    func restoreSkimOriginBeforeCanonicalTransport() {
        if playingImportedCommentary != nil, heldMarginVoice?.kind != .shared { stopImportedCommentaryPlayback(resumeSource: false) } // Add a Margin holds the voice and moves the source under it (#1672)
        skimBridge.restoreOriginBeforeCanonicalTransport()
    }
}

extension Gate1AppModel: SkimBridgeHost {
    var skimHiddenSenders: HiddenSenders { hiddenSenders.current }

    var skimBridgeState: SkimBridgeState? {
        get { snapshot.skimBridgeState }
        set { snapshot.skimBridgeState = newValue }
    }

    var skimAvailability: (forward: Bool, backward: Bool) {
        get { (snapshot.canSkimForward, snapshot.canSkimBackward) }
        set {
            // Two assignments, as before: each one runs the snapshot observer once.
            snapshot.canSkimForward = newValue.forward
            snapshot.canSkimBackward = newValue.backward
        }
    }

    var skimSourceIsPlaying: Bool { snapshot.status.isPlaybackActive }

    var skimSourceMayReturnOnItsOwn: Bool { sourceMayReturnAfterSleepTimer }

    var skimCurrentMediaTimeMs: Int? { isTextReadingSnapshot ? snapshot.currentTextStart : snapshot.currentMediaTimeMs }

    var skimUsesTextPositions: Bool { isTextReadingSnapshot }

    var skimSource: SkimSource? {
        guard !snapshot.isRecording, store != nil else { return nil }
        // The loaded item, whatever page is open: the playhead below is its own. `activeItemId` follows any page, so the Lock
        // Screen offered an unstarted item's Margins and a press played them in the loaded item's place (#7093, #1471).
        let itemId = snapshot.itemId ?? activeItemId
        guard let page = skimPage(itemId) else { return nil }
        if isMediaPlaybackSnapshot {
            return SkimSource(itemId: itemId, durationMs: snapshot.currentPlaybackDurationMs ?? page.mediaDurationMs)
        }
        // A text item read aloud skims by the characters its map placed (#1471).
        return isTextReadingSnapshot ? SkimSource(itemId: itemId, durationMs: nil, usesTextPositions: true) : nil
    }

    /// The item's page as Skim reads it: the open one, or the loaded item's, kept while another page is open (#7093).
    func skimPage(_ itemId: String) -> ItemDetailState? {
        selectedItem.id == itemId ? selectedItem : activePlaybackDetail.flatMap { $0.id == itemId ? $0 : nil }
    }

    var skimStore: SQLiteSessionStore? { store }

    var skimHasEngine: Bool { engine != nil }

    var skimMayStartSummary: Bool {
        !snapshot.isRecording && playingImportedCommentary == nil && playingInterjectionAudioId == nil
            && heldMarginVoice == nil && marginMomentConductor?.isPlayingVoice != true
    }

    /// The speed the summary plays at is the one the listener is hearing the source at: the speaking rate on a text
    /// item, the media speed otherwise (#1471).
    var skimMediaPlaybackRate: Double { isTextReadingSnapshot ? speechPlaybackRateMultiplier : mediaPlaybackRate }

    func skimPauseEngine() throws {
        guard let engine else { return }
        if isTextReadingSnapshot { synchronizeStreamingSpeechAnchorIfNeeded() } // as Pause does for text (#1471)
        defer { // also when only the save failed: the sound has stopped (#7198)
            if engine.snapshot.status == .paused {
                snapshot = engine.snapshot
                if isTextReadingSnapshot { streamingSpeechQueue.relinquishToCanonicalPlayback() }
            }
        }
        snapshot = try engine.pause()
    }

    func skimResumeEngine() throws {
        guard let engine else { return }
        if isTextReadingSnapshot { streamingSpeechQueue.relinquishToCanonicalPlayback() } // as Resume does for text (#1471)
        snapshot = try engine.resumePlayback()
    }

    /// On a text item `mediaTimeMs` is a character offset, and the reader is moved to it, paused or not; the
    /// controller then pauses or resumes it, as it does a media player (#1471).
    func skimSeekOrStage(toMediaTimeMs mediaTimeMs: Int) throws {
        guard let engine else { return }
        listenerMovedSource() // the skim lands somewhere new; Margins it passed don't play (#1656)
        if isTextReadingSnapshot {
            snapshot = try engine.seekText(toCharOffset: mediaTimeMs)
            streamingSpeechQueue.relinquishToCanonicalPlayback()
        } else {
            snapshot = try seekOrStageMedia(engine, toMediaTimeMs: mediaTimeMs)
        }
    }

    func skimBridgeDidFinish() {
        refreshSelectedItemAfterTransport()
    }

    func skimEngineCallFailedWhileCancelling() {
        let current = snapshot
        snapshot = current // re-publish; a stored property rejects a bare self-assignment
    }

    func skimDestinationsWillChange() {
        objectWillChange.send()
    }

    func skimDestinationsChangedWithoutAvailabilityChange() {
        updateGate2CompactState()
    }

    func skimPrepareSummaryAudio(itemId: String, proposalId: String, scene: PortableListeningMapScene) async throws -> Bool {
        guard let store else { return false }
        return try await prepareSummaryBridgeAsset(itemId: itemId, proposalId: proposalId, scene: scene, store: store) != nil
    }

    func skimRecord(_ fields: [String: String]) {
        recordDeveloperDiagnostic("skim.press", fields)
    }

    func skimWarn(_ message: String) {
        reportWarning(message)
    }

    func skimSucceeded(_ message: String) {
        reportSuccess(message)
    }

    func skimConfirmed(_ message: String) {
        reportConfirmation(message)
    }

    func skimFailed(_ error: Error, context: String) {
        reportFailure(error, context: context)
    }
}
