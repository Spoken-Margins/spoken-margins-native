import Foundation
import SessionKit

/// #7152: "hear it without the pauses", and when a just-saved Margin offers it.
extension Gate1AppModel {
    var pauseComparisonServices: PauseComparisonServices {
        PauseComparisonServices(
            analyze: shareMarginSilenceAnalysisHandler,
            render: shareMarginAudioCleanupHandler,
            transcribe: alignedInterjectionTranscriptionHandler,
            pauseOtherAudio: { [weak self] in
                if let self, self.activePlaybackIsPlaying { self.pause() }
            },
            microphoneIsAllowed: { [weak self] in
                if MarginMicrophoneAccess.systemStatus() == .granted { return true }
                return await self?.requestMicrophonePermission() ?? false
            },
            answer: { ShareAutoCleanPreference.hasRecordedDecision ? ShareAutoCleanPreference.isEnabled : nil },
            record: { [weak self] in self?.recordPauseChoice($0) },
            heardBoth: { [weak self] in self?.recordHeardPauses() })
    }

    /// The first-share question answered away from the share screen: the next share opens with it and doesn't ask.
    func recordPauseChoice(_ takesOut: Bool) {
        ShareAutoCleanPreference.record(enabled: takesOut)
        MarginWayTipController.shared.shareQuestionAnswered()
        sharingState.needsAutoCleanDecision = false
        sharingState.autoCleanSelectedEnabled = takesOut
        diagnostics["pauseComparison"] = takesOut ? "chose:takeOut" : "chose:keep"
    }

    /// Ticks the Getting started row.
    func recordHeardPauses() {
        guard !UserDefaults.standard.bool(forKey: GettingStarted.heardPausesKey) else { return }
        objectWillChange.send()
        UserDefaults.standard.set(true, forKey: GettingStarted.heardPausesKey)
    }

    var hasHeardPausesGo: Bool {
        DefaultsCache.standard(GettingStarted.heardPausesKey).bool
            || DefaultsCache.standard(ShareAutoCleanPreference.decisionRecordedKey).bool
    }

    /// A spoken Margin's words were saved. When a share would take enough out of it, and the first-share question was never
    /// answered, the tip on Now offers to play both versions. Nothing shows otherwise. The recording is read off the main
    /// thread, and nothing is stored.
    func offerPauseComparison(after interjection: Interjection, words: AlignedInterjectionTranscript) {
        guard !ShareAutoCleanPreference.hasRecordedDecision, MarginWayTipController.shared.mayStillOfferPauses,
              snapshot.itemId == interjection.itemId, let path = interjection.audioPath else { return }
        let margin = PauseComparisonMargin(audioPath: path, words: words)
        let analyze = shareMarginSilenceAnalysisHandler
        Task { [weak self] in
            guard let comparison = await PauseComparisonFiles.comparison(of: margin, analyze: analyze), let self,
                  self.snapshot.itemId == interjection.itemId, !self.snapshot.isRecording else { return }
            self.diagnostics["pauseComparison"] = "found:ms=\(comparison.innerSavedMs);ums=\(comparison.fillerCount)"
            MarginWayTipController.shared.offerPauses(
                comparison, in: margin, hasAnsweredShareQuestion: ShareAutoCleanPreference.hasRecordedDecision)
        }
    }
}
