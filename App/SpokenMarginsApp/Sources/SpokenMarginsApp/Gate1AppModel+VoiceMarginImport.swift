import Foundation
import SessionKit
import SessionKitPersistence

/// The Add Voice Margin Shortcuts action (#4924) saving a recording it already holds (`VoiceMarginImport`) as a spoken
/// Margin. Where the Margin goes is `AddVoiceMarginAction`'s; these two put it on an item. Both leave the words to the
/// ordinary transcription, which runs after the save and never holds it up.
extension Gate1AppModel {
    /// Saves `audioPath` as a spoken Margin on `itemId`'s saved session, at its saved place, while whatever is playing
    /// carries on (`StoredSessionMargin.addSpoken`). Returns the title of the item that received it. Throws
    /// `StoredSessionMargin.Failure` before writing anything when the item isn't in the Library or has no session.
    func addVoiceMarginToStoredItem(id itemId: String, audioPath: String) throws -> String {
        guard let store else { throw StoredSessionMargin.Failure.itemNotFound }
        let saved = try StoredSessionMargin.addSpoken(audioPath: audioPath, itemId: itemId, repository: store)
        voiceMarginSaved(saved.interjection)
        return saved.itemTitle
    }

    /// Saves `audioPath` as a spoken Margin on the item in the player, at the place it has now, through the same
    /// capture the written Margin uses, so the source is paused for the save and put back as the listener left it.
    /// Returns the item's title. Throws before touching playback when nothing is playing or a Margin is being written.
    func addVoiceMarginToPlayer(audioPath: String) throws -> String {
        guard hasActiveSession else { throw AddMarginShortcutError.nothingRunning }
        guard !recordingNavigationIsLocked else { throw AddMarginShortcutError.writingInProgress }
        // Hands-free (#6414): a friend's voice is held, not cut off, and plays on after the save; the screen stays put.
        beginWrittenMargin(answering: nil, entry: .handsFree)
        guard let draft = writtenMarginDraft, let engine else {
            throw AddMarginShortcutError.notSaved(lastError)
        }
        do {
            handItemReturnToHeldVoice(engine) // before the save plays the item under a friend's held voice (#6777, #6414)
            snapshot = try engine.saveSpokenInterjection(captureId: draft.capture.id, audioRef: audioPath)
        } catch {
            // Nothing was saved (the engine keeps the capture open when it refuses): close the draft so the next run starts clean.
            let reason = ListenerErrorText.message(for: error)
            cancelWrittenMargin()
            throw AddMarginShortcutError.notSaved(reason)
        }
        marginCapture.closeDraft()
        settleCardHeldByCapture(answering: draft.reply?.link) // #6350
        playOnVoiceHeldForWriting() // #6414
        clearWrittenMarginJournal(captureId: draft.capture.id)
        if draft.priorWasPlaying { streamingSpeechQueue.resumeAfterInterjection() }
        // The Margin is saved from here on; the engine says which one, so nothing is read back.
        if let saved = engine.lastSavedSpokenInterjection {
            voiceMarginSaved(saved)
        } else {
            refreshMarginRowsInBackground(forItem: draft.capture.itemId)
            refreshSelectedItemInBackground()
        }
        return draft.itemTitle
    }

    /// What follows a saved voice Margin: its words are asked for, the listening signal is counted, and the lists
    /// that show Margins are brought up to date.
    private func voiceMarginSaved(_ interjection: Interjection) {
        scheduleTranscription(for: interjection)
        listeningSignals.spokenMargin(
            sessionId: interjection.sessionId, interjectionId: interjection.id, itemId: interjection.itemId,
            audioURL: interjection.audioPath.flatMap(resolvedInterjectionAudioURL(for:))
        )
        refreshMarginRowsInBackground(forItem: interjection.itemId)
        if activeItemId == interjection.itemId { refreshSelectedItemInBackground() }
    }

    /// Whether a saved Margin names the recording at `audioPath`. True when it can't tell, so a doubt keeps the recording
    /// (`AddVoiceMarginAction` removes a copy only when this is false).
    func voiceMarginIsNamed(_ audioPath: String) -> Bool {
        guard let store, let paths = try? store.allMarginAudioPaths() else { return true }
        return paths.contains(audioPath)
    }
}
