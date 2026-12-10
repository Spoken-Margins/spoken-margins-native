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

    /// What the timer is doing. `itemRemaining` is the item's time left as the player shows it, for End of Item.
    func sleepTimerDescription(itemRemaining: SleepTimerPolicy.ItemTimeLeft?) -> String {
        SleepTimerPolicy.description(
            state: sleepTimerState, remainingSeconds: sleepTimerRemainingSeconds, noun: sleepTimerNoun, itemRemaining: itemRemaining)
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
        SleepTimerPolicy.endOfChapterTarget(chapters: selectedItem.mediaChapters, currentMediaTimeMs: snapshot.currentMediaTimeMs) != nil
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
        guard let state = SleepTimerPolicy.arm(mode, now: Date(), chapters: selectedItem.mediaChapters, currentMediaTimeMs: snapshot.currentMediaTimeMs) else { return }
        sleepTimerState = state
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
    /// timer into this very item (#5736). The carry is keyed by the item, not by how it starts, so every route that
    /// starts it (a Spoken Note's chosen version starts it a second time) keeps the timer; any other item clears it.
    /// The carry lasts while the timer runs, so a later start of that same item (from the Library, or a Spoken Note's
    /// version restart) keeps it too; that is the price of keying it by item rather than by trigger.
    /// Any start that reaches here also ends the queue's advance gap, so Next is offered again.
    func cancelSleepTimerUnlessCarried(into itemId: String) {
        PlayQueueController.advanceInFlight = nil
        if let carried = PlayQueueController.carriedSleepTimerItemId, carried == itemId, sleepTimerIsActive { return }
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
                // Four steps a second while the volume falls, so the fade is smooth rather than ten drops.
                try? await Task.sleep(for: self.sleepTimerFade.tracker.isFading ? .milliseconds(250) : .seconds(1))
            }
        }
    }

    func reconcileSleepTimer(now: Date) {
        if let mode = SleepTimerPolicy.reconcile(
            state: &sleepTimerState, remainingSeconds: &sleepTimerRemainingSeconds,
            now: now, isRecording: snapshot.isRecording,
            currentMediaTimeMs: snapshot.currentMediaTimeMs, chapters: selectedItem.mediaChapters
        ) {
            if snapshot.status.isPlaybackActive { pause() }
            releaseOwnMarginReturn()
            cancelSleepTimer() // after the pause, so the volume comes back for the next time the listener plays
            sleepTimerExpired(mode)
        } else {
            // Only what the listener hears is warned and faded: a paused source or a recording is left alone.
            let heard = snapshot.status.isPlaybackActive && !snapshot.isRecording
            let phase = heard
                ? SleepTimerPolicy.phase(state: sleepTimerState, now: now, currentMediaTimeMs: snapshot.currentMediaTimeMs, chapters: selectedItem.mediaChapters)
                : .running
            applySleepTimerEffects(sleepTimerFade.tracker.apply(phase))
        }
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
