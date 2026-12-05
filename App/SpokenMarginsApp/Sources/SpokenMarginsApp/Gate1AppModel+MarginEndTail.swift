import Foundation
import SessionKit
import SessionKitAudio

/// "Missed tries to end the Margin?" on the Margin sheet (#5593). The rules are in SessionKit (`MarginEndAttemptTail`,
/// `SessionEngine.removeEndTail`) and SessionKitAudio (`MarginEndTailRemoval`); this file only carries the sheet's taps
/// to them.
extension Gate1AppModel {
    /// The "Leave in" answers, pointed at their file the first time anything reads or sets one.
    func marginEndTailLeaveIns() -> MarginEndTailLeaveIns {
        if !MarginEndTailLeaveIns.shared.isConfigured, let support = try? applicationSupportDirectory() {
            MarginEndTailLeaveIns.shared.use(fileURL: MarginEndTailLeaveIns.standardFileURL(applicationSupport: support))
        }
        return MarginEndTailLeaveIns.shared
    }

    /// The tail to ask about for this Margin, or nil. Cheap: one file check beside the pure rule.
    func marginEndTail(for margin: Interjection) -> MarginEndAttemptTail? {
        let audioExists = margin.audioPath.flatMap { resolvedInterjectionAudioURL(for: $0) } != nil
        return MarginEndAttemptTail.find(interjection: margin, audioFileExists: audioExists, leftIn: marginEndTailLeaveIns().all)
    }

    /// "Leave in": the words stay, and this tail is never asked about again.
    func leaveInMarginEndTail(_ margin: Interjection, tail: MarginEndAttemptTail) {
        marginEndTailLeaveIns().leaveIn(sessionId: margin.sessionId, interjectionId: margin.id, tailTokens: tail.tokens)
        recordDeveloperDiagnostic("margin.endTail.leaveIn", ["tokens": String(tail.tokens.count)])
    }

    /// "Remove": the recording and the words lose the tail together, or nothing changes (nil). This Margin's own
    /// playback stops first; a playing source is left alone.
    func removeMarginEndTail(_ margin: Interjection, tail: MarginEndAttemptTail) async -> MarginEndTailRemoval.Removal? {
        guard let path = margin.audioPath, let audioURL = resolvedInterjectionAudioURL(for: path) else { return nil }
        if isPlayingInterjectionAudio(margin) { stopInterjectionAudioPlayback() }
        let before = MarginEndAttemptTail.Words(margin)
        guard let prepared = await MarginEndTailRemoval.prepare(tail: tail, before: before, audioURL: audioURL) else {
            recordDeveloperDiagnostic("margin.endTail.remove", ["result": "notPrepared"])
            return nil
        }
        let removal = MarginEndTailRemoval.commit(
            prepared,
            writeWords: { before, after in writeMarginEndTailWords(margin, tail: tail, before: before, after: after) },
            putBackWords: { before, after in putBackMarginEndTailWords(margin, before: before, after: after) }
        )
        recordDeveloperDiagnostic("margin.endTail.remove", ["result": removal == nil ? "failed" : "removed"])
        refreshMarginRowsInBackground(forItem: margin.itemId)
        return removal
    }

    /// Undo of Remove, while the sheet is open. False means the removal stands.
    func undoMarginEndTail(_ margin: Interjection, removal: MarginEndTailRemoval.Removal) -> Bool {
        if isPlayingInterjectionAudio(margin) { stopInterjectionAudioPlayback() }
        let undone = removal.undo(
            putBackWords: { before, after in putBackMarginEndTailWords(margin, before: before, after: after) },
            writeWords: { before, after in
                var written = false
                run { engine in
                    written = try engine.putBackEndTail(interjectionId: margin.id, sessionId: margin.sessionId, before: after, after: before)
                    snapshot = engine.snapshot
                }
                return written
            }
        )
        refreshMarginRowsInBackground(forItem: margin.itemId)
        return undone
    }

    /// Deletes recordings kept for an Undo that the app was killed before finishing (`*.before-trim`): the removal
    /// stands. Run once at launch, beside the cut-short marks' setup.
    func sweepMarginEndTailBackups() {
        guard let support = try? applicationSupportDirectory() else { return }
        let removed = MarginEndTailRemoval.sweepLeftoverBackups(in: support)
        if removed > 0 { recordDeveloperDiagnostic("margin.endTail.backupSwept", ["count": String(removed)]) }
    }

    private func writeMarginEndTailWords(
        _ margin: Interjection, tail: MarginEndAttemptTail, before: MarginEndAttemptTail.Words, after: MarginEndAttemptTail.Words
    ) -> Bool {
        var written = false
        run { engine in
            written = try engine.removeEndTail(interjectionId: margin.id, sessionId: margin.sessionId, tail: tail, before: before)
            snapshot = engine.snapshot
        }
        return written
    }

    private func putBackMarginEndTailWords(
        _ margin: Interjection, before: MarginEndAttemptTail.Words, after: MarginEndAttemptTail.Words
    ) -> Bool {
        var written = false
        run { engine in
            written = try engine.putBackEndTail(interjectionId: margin.id, sessionId: margin.sessionId, before: before, after: after)
            snapshot = engine.snapshot
        }
        return written
    }
}
