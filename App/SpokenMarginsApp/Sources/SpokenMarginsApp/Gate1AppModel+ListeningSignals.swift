import SessionKit
import SessionKitAudio

extension Gate1AppModel {
    /// Shared post-save hook for the app, Live Activity and Watch completion routes.
    func transcribeAndRecordSavedSpokenMargin() {
        transcribeAndRecordSavedSpokenMargin(endedByPhrase: false)
    }

    /// `endedByPhrase` is true only when the spoken "stop margin" ended the Margin (#3940): the Margin is marked before
    /// its transcription is scheduled, so the job cuts the phrase from its audio and words. Every other save leaves it
    /// unmarked and keeps everything.
    /// `hearItLandWillRun` is `HearItLand.order`'s answer for this save: the speech card then waits for the playback (#4715).
    /// The Margin is the one the save stored (`engine.lastStoredMargin`), read from its own session: a thought saved while
    /// the week plays is filed on its source's session, never the playing one (#5630, audit 09).
    func transcribeAndRecordSavedSpokenMargin(endedByPhrase: Bool, hearItLandWillRun: Bool = false) {
        guard let interjection = savedMarginNeedingTranscription() else { return }
        if endedByPhrase { MarginEndPhraseEndLedger.shared.markEndedByPhrase(interjectionId: interjection.id) }
        scheduleTranscription(for: interjection)
        SpeechAskController.shared.spokenMarginSaved(isWritten: interjection.captureKind == .written, hearItLandWillRun: hearItLandWillRun) // the app's one line before iOS's prompt (#5016)
        recordSpokenMarginSignal(interjection)
    }

    /// A finish can save its Margin and then fail to resume playback (the engine saves first).
    /// `stored` is the Margin the engine stored (`lastStoredMargin`), read from its own session; it still counts, once.
    func recordSpokenMarginSavedBeforeFailure(_ stored: Interjection?) {
        guard store != nil, let saved = SavedMarginTranscription.stored(stored, loadSession: loadMarginsOfSession) else { return }
        recordSpokenMarginSignal(saved)
    }

    /// The Margin the last finish stored, when it still waits for its words.
    func savedMarginNeedingTranscription() -> Interjection? {
        guard store != nil else { return nil }
        return SavedMarginTranscription.margin(saved: engine?.lastStoredMargin, loadSession: loadMarginsOfSession)
    }

    private func loadMarginsOfSession(_ sessionId: String) throws -> [Interjection] {
        guard let store else { return [] }
        return try store.loadInterjections(sessionId: sessionId)
    }

    private func recordSpokenMarginSignal(_ interjection: Interjection) {
        listeningSignals.spokenMargin(sessionId: interjection.sessionId, interjectionId: interjection.id, itemId: interjection.itemId,
                                      audioURL: interjection.audioPath.flatMap(resolvedInterjectionAudioURL(for:)))
    }
}
