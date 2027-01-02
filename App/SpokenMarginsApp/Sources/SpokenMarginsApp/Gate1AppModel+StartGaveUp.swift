import Foundation
import SessionKit
import UIKit

/// A start the engine gave up on, told to the listener (#5905). When a voice never made a sound or a podcast never
/// loaded, "Preparing voice…" used to turn back into Play and the title with no word of why. What counts and the words
/// are `PlaybackStartGaveUp` (SessionKit, host-tested); this file only reads the snapshot into it, puts the line in the
/// Now pane's title slot and the mini player's percentage slot, and shows one banner with a Retry.
extension Gate1AppModel {
    var playbackStartForGiveUp: PlaybackStartGaveUp.Start {
        .init(itemId: snapshot.itemId, status: snapshot.status, lastFailure: snapshot.lastFailure)
    }

    /// Another voice has the transport over the failed item (a friend's Margin heard in a dead episode's place, a shared
    /// Margin, the listener's own Margin, a recording): the give-up words would contradict what is sounding, and Play
    /// would reach that voice, not the start. The same tests `playPause()` routes by: a Margin moment holds Play only
    /// while its voice plays, not while it lets the source play between Margins (audit of 8485465).
    private var anotherVoiceHasTransport: Bool {
        marginMomentConductor?.isPlayingVoice == true || playingImportedCommentary != nil || ownMarginVoiceHasTransport
            || marginVoiceIsHeldForRecording || snapshot.skimBridgeState != nil
    }

    /// The words for the Now pane's title slot and the mini player's percentage slot: "Preparing voice…" while a start is
    /// silent, the give-up line after one ended without sound, nil otherwise (the title or the percentage show).
    var playbackStartSlotText: String? {
        PlaybackStartGaveUp.slotText(playbackStartForGiveUp, isMedia: isMediaPlaybackSnapshot, anotherVoiceHasTransport: anotherVoiceHasTransport,
                                     wait: snapshot.audioWait, offline: connectivity.isOffline)
    }

    /// The mini player's form of the same slot: the give-up words are shorter there (`PlaybackStartGaveUp.shortLine`).
    var miniPlayerStartSlotText: String? {
        PlaybackStartGaveUp.slotText(playbackStartForGiveUp, isMedia: isMediaPlaybackSnapshot, short: true, anotherVoiceHasTransport: anotherVoiceHasTransport,
                                     wait: snapshot.audioWait, offline: connectivity.isOffline)
    }

    /// The last start ended without sound, so the slot shows the give-up line rather than the waiting words.
    var playbackStartGaveUp: Bool {
        PlaybackStartGaveUp.isGivenUp(playbackStartForGiveUp, anotherVoiceHasTransport: anotherVoiceHasTransport)
    }

    /// Called on every snapshot change. On the change that ends a start without sound, the banner says so and offers
    /// Retry, unless a friend's Margins are already being heard in the episode's place (they say it can't play). A start
    /// that plays, or a new attempt, takes a stale Retry away.
    func noteStartGaveUp(from old: SessionSnapshot, friendMarginsTookIt: Bool) {
        if snapshot.status.isPlaybackActive {
            withdrawRetryOffer(PlaybackStartGaveUp.retryKey)
            return
        }
        let before = PlaybackStartGaveUp.Start(itemId: old.itemId, status: old.status, lastFailure: old.lastFailure)
        guard PlaybackStartGaveUp.justGaveUp(from: before, to: playbackStartForGiveUp), !friendMarginsTookIt, !anotherVoiceHasTransport else { return }
        let itemId = snapshot.itemId
        reportFailure(
            // a start, the voice's stall pause (#5926), or a stop after it started (#7196)
            PlaybackStartGaveUp.bannerMessage(playbackStartForGiveUp, isMedia: isMediaPlaybackSnapshot, offline: connectivity.isOffline),
            itemId: itemId,
            retry: UserFeedbackEvent.Retry(key: PlaybackStartGaveUp.retryKey, action: { [weak self] in
                self?.retryGivenUpStart(itemId: itemId)
            })
        )
        // `reportFailure` wrote the banner's words; bug reports keep the engine's own reason (#1965).
        diagnostics["recentFailure"] = snapshot.lastFailure ?? "playback_start_failed"
    }

    /// iOS is taking back the background time over a silent start or wait (#7196): end it now.
    func giveUpSilentPlayback() {
        guard let engine else { return }
        snapshot = engine.giveUpSilentPlayback(reason: "background_time_expired")
    }

    /// One `playback.wait` line for a silence of five seconds or more that has ended (#7196). No title or address.
    func recordEndedPlaybackWait() {
        guard let ended = engine?.takeEndedWait() else { return }
        recordDeveloperDiagnostic("playback.wait", [
            "audio": ended.source.rawValue,
            "seconds": String(ended.seconds),
            "outcome": ended.outcome,
            "offline": String(connectivity.isOffline),
            "background": String(UIApplication.shared.applicationState == .background)
        ])
    }

    /// The banner's Retry: the same as tapping Play on that item, and nothing once anything else has happened.
    private func retryGivenUpStart(itemId: String?) {
        guard snapshot.itemId == itemId, playbackStartGaveUp else { return } // only while the failed start is what Play reaches
        playPauseTapped()
    }
}
