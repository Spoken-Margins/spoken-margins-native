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

    /// "Remove": the recording and the words lose the tail together, or nothing changes (nil to `done`). This
    /// Margin's own playback stops first; a playing source is left alone. The file work (cut, backup, swap) runs off
    /// the main thread; the words are one engine write on it, as every Margin tap's is.
    func removeMarginEndTail(
        _ margin: Interjection, tail: MarginEndAttemptTail, done: @escaping (MarginEndTailRemoval.Removal?) -> Void
    ) {
        guard let path = margin.audioPath, let audioURL = resolvedInterjectionAudioURL(for: path) else { return done(nil) }
        if isPlayingInterjectionAudio(margin) { stopInterjectionAudioPlayback() }
        let before = MarginEndAttemptTail.Words(margin)
        Task {
            var removal: MarginEndTailRemoval.Removal?
            if let prepared = await MarginEndTailRemoval.prepare(tail: tail, before: before, audioURL: audioURL) {
                let backedUp = (try? await Self.offMain { MarginEndTailRemoval.backUp(prepared) }) ?? false
                let written = backedUp && hangTelemetry.labels.scoped("marginEndTail.remove") {
                    writeMarginEndTailWords(margin, tail: tail, before: prepared.before, after: prepared.after)
                }
                let swapped = written ? ((try? await Self.offMain { MarginEndTailRemoval.swapIn(prepared) }) ?? false) : false
                if swapped {
                    removal = MarginEndTailRemoval.removal(for: prepared)
                } else {
                    if written {
                        hangTelemetry.labels.scoped("marginEndTail.putBack") {
                            _ = putBackMarginEndTailWords(margin, before: prepared.before, after: prepared.after)
                        }
                    }
                    _ = try? await Self.offMain { MarginEndTailRemoval.discard(prepared) }
                }
            }
            recordDeveloperDiagnostic("margin.endTail.remove", ["result": removal == nil ? "failed" : "removed"])
            refreshMarginRowsInBackground(forItem: margin.itemId)
            done(removal)
        }
    }

    /// Undo of Remove, while the sheet is open. `done(false)` means the removal stands.
    func undoMarginEndTail(_ margin: Interjection, removal: MarginEndTailRemoval.Removal, done: @escaping (Bool) -> Void) {
        guard removal.beginUndo() else { return done(false) }
        if isPlayingInterjectionAudio(margin) { stopInterjectionAudioPlayback() }
        Task {
            let wordsBack = hangTelemetry.labels.scoped("marginEndTail.undo") {
                putBackMarginEndTailWords(margin, before: removal.before, after: removal.after)
            }
            guard wordsBack else {
                removal.cancelUndo()
                return done(false)
            }
            guard (try? await Self.offMain { removal.restoreRecording() }) ?? false else {
                hangTelemetry.labels.scoped("marginEndTail.undo") {
                    _ = writeMarginEndTailWordsBack(margin, removal: removal)
                }
                removal.cancelUndo()
                refreshMarginRowsInBackground(forItem: margin.itemId)
                return done(false)
            }
            refreshMarginRowsInBackground(forItem: margin.itemId)
            done(true)
        }
    }

    /// The sheet closed or Tidy was answered: the removal stands; its backup is deleted off the main thread.
    func finishMarginEndTail(_ removal: MarginEndTailRemoval.Removal) {
        Task.detached(priority: .utility) { removal.finish() }
    }

    /// Deletes recordings kept for an Undo that the app was killed before finishing (`*.before-trim`): the removal
    /// stands. Started once at launch, off the main thread.
    func sweepMarginEndTailBackups() {
        Task.detached(priority: .utility) { _ = MarginEndTailRemoval.sweepLeftoverBackups() }
    }

    /// Re-applies the removal's words when its recording couldn't be put back, so words and audio stay matched.
    private func writeMarginEndTailWordsBack(_ margin: Interjection, removal: MarginEndTailRemoval.Removal) -> Bool {
        var written = false
        run { engine in
            written = try engine.putBackEndTail(interjectionId: margin.id, sessionId: margin.sessionId, before: removal.after, after: removal.before)
            snapshot = engine.snapshot
        }
        return written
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
