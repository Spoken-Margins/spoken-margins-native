import AVFoundation
import Foundation
import SessionKit

/// The sleep timer, moved out of `Gate1AppModel.swift` (hot-file ratchet, #1538), now with a warning cue a minute
/// before the end and a fade over the last ten seconds (#1979). `SleepTimerPolicy` and `SleepTimerFadeTracker` in
/// SessionKit decide; this applies the result to the player.
extension Gate1AppModel {
    var sleepTimerIsActive: Bool {
        SleepTimerPolicy.isActive(sleepTimerState)
    }

    /// What the timer is doing. `itemRemaining` is the item's time left as the player shows it, for End of Item; End of
    /// Chapter reads the chapter's time left (#5736).
    func sleepTimerDescription(itemRemaining: SleepTimerPolicy.ItemTimeLeft?) -> String {
        SleepTimerPolicy.description(
            state: sleepTimerState, remainingSeconds: sleepTimerRemainingSeconds, noun: sleepTimerNoun, itemRemaining: itemRemaining,
            chapterRemaining: sleepTimerChapterTimeLeft)
    }

    /// The time left in the chapter End of Chapter stops at, at the listener's speed, for its row, readout and strip
    /// (#5736 Design, Screens 1, 4 and 8). A running End of Chapter timer counts to its own chapter's end.
    var sleepTimerChapterTimeLeft: SleepTimerPolicy.ItemTimeLeft? {
        let armedChapter: String?
        if case .armed(.endOfChapter, _, let chapterId) = sleepTimerState { armedChapter = chapterId } else { armedChapter = nil }
        return SleepTimerPolicy.chapterTimeLeft(
            chapters: playingMediaChapters, currentMediaTimeMs: snapshot.currentMediaTimeMs, chapterId: armedChapter,
            rate: mediaPlaybackRate)
    }

    /// What VoiceOver and the Large Content Viewer say for the moon chip. End of Chapter keeps its name, as the chip
    /// shows it, with the chapter's time left after it; everything else reads as the popover's readout.
    func sleepTimerAccessibilityLabel(itemRemaining: SleepTimerPolicy.ItemTimeLeft?) -> String {
        if case .armed(.endOfChapter, _, _) = sleepTimerState {
            return sleepTimerChapterTimeLeft.map { "End of Chapter, \($0.spokenText) left" } ?? "End of Chapter"
        }
        return sleepTimerDescription(itemRemaining: itemRemaining)
    }

    /// The words beside the moon on the Sleep button in Listening options, or nil for the moon alone (#4781).
    func sleepTimerCompactButtonText(itemRemaining: SleepTimerPolicy.ItemTimeLeft?) -> String? {
        SleepTimerPolicy.compactButtonText(
            state: sleepTimerState, remainingSeconds: sleepTimerRemainingSeconds, noun: sleepTimerNoun, itemRemaining: itemRemaining)
    }

    /// What the listener calls the item playing, for End of Item's words: "Episode", "PDF", "Note" (#5736).
    var sleepTimerNoun: SourceNoun {
        selectedItem.isSpokenNote ? .note : selectedItem.sourceNoun
    }

    var canUseEndOfChapterSleepTimer: Bool {
        SleepTimerPolicy.endOfChapterTarget(chapters: playingMediaChapters, currentMediaTimeMs: snapshot.currentMediaTimeMs) != nil
    }

    /// End of Item is offered while an item is loaded and hasn't finished, chapters or not (#5736).
    var canUseEndOfItemSleepTimer: Bool {
        hasActiveSession && snapshot.itemId != nil && snapshot.phase != .finished
    }

    /// The available queued items in the order they would start, with their full lengths at the listener's speed, for
    /// the sleep popover's stop line and strip (#5736). A length is known for audio with a duration and for text with a
    /// character count; otherwise it is nil.
    var sleepTimerQueuedItems: [SleepTimerStopPreview.QueuedItem] {
        let rows = Dictionary(libraryItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let playing = snapshot.itemId
        return PlayQueueController.current(self).itemIds.compactMap { id in
            guard id != playing, let row = rows[id] else { return nil }
            return SleepTimerStopPreview.QueuedItem(title: row.title, seconds: queuedLengthSeconds(row))
        }
    }

    private func queuedLengthSeconds(_ row: LibraryItemRow) -> Double? {
        if let ms = row.mediaDurationMs, ms > 0 {
            let rate = mediaPlaybackRate.isFinite && mediaPlaybackRate > 0 ? mediaPlaybackRate : 1
            return Double(ms) / 1_000 / rate
        }
        if let characters = row.textCharacterCount, characters > 0 {
            return ListeningTimeEstimator.estimate(
                totalCharacters: characters, charactersHeard: 0, playbackSpeed: speechPlaybackRateMultiplier)?.totalSeconds
        }
        return nil
    }

    func armSleepTimer(_ mode: SleepTimerMode) {
        guard let state = SleepTimerPolicy.arm(mode, now: Date(), chapters: playingMediaChapters, currentMediaTimeMs: snapshot.currentMediaTimeMs) else { return }
        sleepTimerState = state
        sleepTimerFade.sourceHold.note(.listener(.armedTimer)) // a listener setting a new timer is awake: an earlier timer's hold ends
        startSleepTimerTicker()
        reconcileSleepTimer(now: Date())
    }

    func extendSleepTimerBy15Minutes() {
        let now = Date()
        sleepTimerState = SleepTimerPolicy.extend(sleepTimerState, now: now)
        startSleepTimerTicker()
        reconcileSleepTimer(now: now) // sees the longer time left, so a faded volume comes back
    }

    func cancelSleepTimer() {
        PlayQueueController.carriedSleepTimerItemId = nil
        sleepTimerFade.ticker?.cancel()
        sleepTimerFade.ticker = nil
        sleepTimerState = .inactive
        sleepTimerRemainingSeconds = nil
        applySleepTimerEffects(sleepTimerFade.tracker.reset())
    }

    /// A new item is starting: the timer ends as for any new start, unless the queue's own advance carried a minutes
    /// timer into this very item (#5736). The carry is consumed by the first start of that item to reach a session, so
    /// any later start, of that item or another (a Library tap, a queue row, Next), clears the timer as the Design's
    /// Behaviour 9 says. A queued Spoken Note whose chosen version is the other one reaches here only once, through its
    /// routed start (`startSpokenNoteThroughChosenVersion` returns before a session for the first), so it keeps the carry.
    /// Any start that reaches here also ends the queue's advance gap, so Next is offered again.
    func cancelSleepTimerUnlessCarried(into itemId: String) {
        PlayQueueController.advanceInFlight = nil
        let carried = PlayQueueController.carriedSleepTimerItemId
        PlayQueueController.carriedSleepTimerItemId = nil
        if carried == itemId, sleepTimerIsActive { return }
        cancelSleepTimer()
    }

    /// The item reached its end while the sleep timer said to stop there (#5736): End of Item, minutes whose time was up,
    /// End of Chapter with the item ending first. One path for a natural end, Mark complete and a skip past an article's
    /// end, so the timer is never left pinned to an item that has ended. A deferred expiry waits for its recording.
    func sleepTimerReachedItemEnd(_ gate: SleepTimerQueueGate) {
        guard case .stopHere(let reason) = gate else { return }
        let mode: SleepTimerMode
        switch (reason, sleepTimerState) {
        case (.deferred, _): return
        case (.endOfItem, _): mode = .endOfItem
        case (.chapter, _): mode = .endOfChapter
        case (.expired, .armed(let armed, _, _)): mode = armed
        case (.expired, _): return
        }
        cancelSleepTimer()
        sleepTimerFade.sourceHold.note(.timerEnded(sessionId: snapshot.sessionId)) // a Margin playing at the end can't start it again
        // The chapter it was set for never came: the item ended first, so there is nothing to confirm.
        guard mode != .endOfChapter else { return }
        sleepTimerExpired(mode)
    }

    private func startSleepTimerTicker() {
        sleepTimerFade.ticker?.cancel()
        sleepTimerFade.ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.reconcileSleepTimer(now: Date())
                // Four steps a second while the volume falls, so the fade is smooth rather than ten drops; ten looks a
                // second for a sentence's end, so little of the next sentence is heard (#7107).
                let tracker = self.sleepTimerFade.tracker
                let milliseconds = tracker.isAwaitingSentenceEnd ? 100 : tracker.isFading ? 250 : 1_000
                try? await Task.sleep(for: .milliseconds(milliseconds))
            }
        }
    }

    func reconcileSleepTimer(now: Date) {
        if let mode = SleepTimerPolicy.reconcile(
            state: &sleepTimerState, remainingSeconds: &sleepTimerRemainingSeconds,
            now: now, isRecording: snapshot.isRecording,
            currentMediaTimeMs: snapshot.currentMediaTimeMs, chapters: playingMediaChapters
        ) {
            endForSleepTimer(mode, at: "set_time")
        } else {
            // Only what the listener hears is warned and faded: a paused source or a recording is left alone.
            let heard = snapshot.status.isPlaybackActive && !snapshot.isRecording
            let phase = heard
                ? SleepTimerPolicy.phase(state: sleepTimerState, now: now, currentMediaTimeMs: snapshot.currentMediaTimeMs, chapters: playingMediaChapters)
                : .running
            let sentenceEnds = heard
                ? (sessionAudioPlaybackClient ?? audioPlaybackClientOverride)?.spokenSentenceEndsWhereVolumeCannotFade()
                : nil
            applySleepTimerEffects(sleepTimerFade.tracker.apply(phase, sentenceEnds: sentenceEnds))
        }
    }

    private func endForSleepTimer(_ mode: SleepTimerMode, at moment: String) {
        // For Diagnostics: what ended it, and how long the timer still had.
        diagnostics["sleepTimer.ended"] = "\(moment) secondsLeft=\(sleepTimerRemainingSeconds ?? 0)"
        if snapshot.status.isPlaybackActive { pause() }
        // A voice already playing over the paused source (a friend's Margin, a Margin moment, a Skim summary) still
        // owes it back when it ends; the hold refuses every such return until the listener plays it again.
        sleepTimerFade.sourceHold.note(.timerEnded(sessionId: snapshot.sessionId))
        releaseOwnMarginReturn()
        cancelSleepTimer() // after the pause, so the volume comes back for the next time the listener plays
        sleepTimerExpired(mode)
    }

    private func applySleepTimerEffects(_ effects: [SleepTimerFadeTracker.Effect]) {
        let usual: Double = mixesWithOtherAudio ? mixedPlaybackVolume : 1
        for effect in effects {
            switch effect {
            case .playWarningCue:
                diagnostics["sleepTimer.warningCue"] = sleepTimerFade.playWarningCue()
            case .setVolumeFactor(let factor):
                setSleepTimerPlaybackVolume(usual * factor)
            case .restoreVolume:
                setSleepTimerPlaybackVolume(usual)
            case .stopAtSentenceEnd:
                if case .armed(let mode, _, _) = sleepTimerState { endForSleepTimer(mode, at: "sentence_end") }
            }
        }
    }

    private func setSleepTimerPlaybackVolume(_ volume: Double) {
        try? (sessionAudioPlaybackClient ?? audioPlaybackClientOverride)?.setPlaybackVolume(Float(volume))
    }
}

/// What the sleep timer keeps between ticks: its ticker, what it has already done for this countdown, and the
/// quiet cue that says a minute is left.
@MainActor
final class SleepTimerFadeController {
    var ticker: Task<Void, Never>?
    var tracker = SleepTimerFadeTracker()
    /// Set when the timer ends; nothing already under way starts the source again until the listener starts something.
    var sourceHold = SleepTimerSourceHold()
    private var cuePlayer: AVAudioPlayer?

    /// A soft chime under the listener's own audio. Returns what happened, for Diagnostics.
    func playWarningCue() -> String {
        #if os(iOS)
        guard AVAudioSession.sharedInstance().category == .playback else { return "skipped:session_not_playback" }
        #endif
        do {
            let player = try AVAudioPlayer(data: PlaybackStartChime.wavData())
            player.volume = 0.35
            cuePlayer = player
            return player.play() ? "played" : "skipped:player_refused"
        } catch {
            return "skipped:\(SafeErrorText.describe(error))"
        }
    }
}
