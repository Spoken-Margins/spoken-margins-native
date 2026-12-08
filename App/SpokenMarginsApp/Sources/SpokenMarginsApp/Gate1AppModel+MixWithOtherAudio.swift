import Foundation
import Security
import SessionKit
import SessionKitAI
import SessionKitAudio
import SessionKitSharing
import SessionKitSupertonic
import SessionKitPersistence
import SessionKitFeeds
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(PDFKit)
import PDFKit
#endif

/// Mixing Spoken Margins with other apps' audio (#1022), offered by one remembered switch, Play over music (#4677), and
/// started only by the listener's tap for each item (#6018).
/// `showsMixWithOtherAudioOption` is that switch (its key is kept so the previous build still reads it);
/// `mixesWithOtherAudio` and `lowersBackgroundAudio` are what the playing item does now.
extension Gate1AppModel {
    func mixWithOtherAudioAvailabilityChanged() {
        UserDefaults.standard.set(
            showsMixWithOtherAudioOption,
            forKey: Self.showsMixWithOtherAudioOptionKey
        )
        if !showsMixWithOtherAudioOption, mixesWithOtherAudio {
            setMixesWithOtherAudio(false)
        }
        diagnostics["mixWithOtherAudioAvailable"] = showsMixWithOtherAudioOption ? "true" : "false"
    }

    func setMixesWithOtherAudio(_ enabled: Bool) {
        guard playingImportedCommentary == nil else {
            reportWarning("Return to Source before changing audio mixing.")
            return
        }
        guard enabled != mixesWithOtherAudio else { return }
        guard !enabled || showsMixWithOtherAudioOption else {
            reportFailure("Turn on Play over music in Settings first.")
            return
        }
        let audio = sessionAudioPlaybackClient ?? audioPlaybackClientOverride
        do {
            if enabled {
                gate2CompactControls.setNowPlayingEnabled(false)
                audio?.setRemoteCommandHandlingEnabled(false)
                try audio?.setMixesWithOtherAudio(true)
                try audio?.setPlaybackVolume(Float(mixedPlaybackVolume))
            } else {
                try audio?.setLowersBackgroundAudio(false)
                try audio?.setMixesWithOtherAudio(false)
                try audio?.setPlaybackVolume(1)
                audio?.setRemoteCommandHandlingEnabled(true)
                gate2CompactControls.setNowPlayingEnabled(true)
            }
            mixesWithOtherAudio = enabled
            if !enabled { lowersBackgroundAudio = false }
            diagnostics["mixWithOtherAudio"] = enabled ? "enabled_for_session" : "disabled"
            diagnostics["spokenMarginsPlaybackVolume"] = String(format: "%.2f", enabled ? mixedPlaybackVolume : 1)
            updateGate2CompactState()
        } catch {
            if enabled {
                try? audio?.setMixesWithOtherAudio(false)
                try? audio?.setPlaybackVolume(1)
                audio?.setRemoteCommandHandlingEnabled(true)
                gate2CompactControls.setNowPlayingEnabled(true)
            } else {
                gate2CompactControls.setNowPlayingEnabled(false)
                audio?.setRemoteCommandHandlingEnabled(false)
                try? audio?.setMixesWithOtherAudio(true)
                try? audio?.setLowersBackgroundAudio(lowersBackgroundAudio)
                try? audio?.setPlaybackVolume(Float(mixedPlaybackVolume))
            }
            reportFailure(error, context: "Audio mixing update failed")
        }
    }

    func setLowersBackgroundAudio(_ enabled: Bool) {
        guard mixesWithOtherAudio, enabled != lowersBackgroundAudio else { return }
        let audio = sessionAudioPlaybackClient ?? audioPlaybackClientOverride
        do {
            try audio?.setLowersBackgroundAudio(enabled)
            lowersBackgroundAudio = enabled
        } catch {
            try? audio?.setLowersBackgroundAudio(lowersBackgroundAudio)
            reportFailure(error, context: "Background audio update failed")
        }
    }

    func mixedPlaybackVolumeChanged() {
        mixedPlaybackVolume = max(0, min(Self.mixedPlaybackVolumeMaximum, mixedPlaybackVolume))
        UserDefaults.standard.set(mixedPlaybackVolume, forKey: Self.mixedPlaybackVolumeKey)
        guard mixesWithOtherAudio else { return }
        do {
            try (sessionAudioPlaybackClient ?? audioPlaybackClientOverride)?.setPlaybackVolume(
                Float(mixedPlaybackVolume)
            )
            diagnostics["spokenMarginsPlaybackVolume"] = String(format: "%.2f", mixedPlaybackVolume)
        } catch {
            reportFailure(error, context: "Spoken Margins volume update failed")
        }
    }

    /// Play alone: exclusive, with Now Playing and the remote commands. Closing the session always ends here.
    func resetMixWithOtherAudioForNewSession() {
        if mixesWithOtherAudio {
            setMixesWithOtherAudio(false)
        } else {
            sessionAudioPlaybackClient?.setRemoteCommandHandlingEnabled(true)
            gate2CompactControls.setNowPlayingEnabled(true)
        }
        diagnostics["mixWithOtherAudio"] = "alone"
    }
}

/// What Play over music needs between calls (#4677). One stored property on the model, so the hot file doesn't grow.
@MainActor
final class MusicMixRuntime {
    /// Other apps' audio now. Tests set it; the app reads the shared audio session.
    var otherAudio: @MainActor () -> InterruptionBackgroundHold.OtherAudio = MusicMixRuntime.audioSessionProbe
    var defaults: UserDefaults = .standard
    /// Set while the Show me sheet's "Play over music" starts playback, so a second tap starts nothing more, and so the
    /// play start it runs keeps the mixing the listener just chose.
    var isStartingOverMusic = false

    static let audioSessionProbe: @MainActor () -> InterruptionBackgroundHold.OtherAudio = {
        #if canImport(AVFoundation) && os(iOS)
        InterruptionBackgroundHold.OtherAudioWatch.audioSession.probe()
        #else
        .init(isPlaying: false, secondaryShouldBeSilenced: false)
        #endif
    }
}

extension Gate1AppModel {
    var otherAudio: @MainActor () -> InterruptionBackgroundHold.OtherAudio {
        get { musicMix.otherAudio }
        set { musicMix.otherAudio = newValue }
    }

    /// The listener's tile: *Music lowered* when true.
    var lowersMusicChoice: Bool { MusicMixPreferences.lowersMusic(musicMix.defaults) }

    /// Another app's music is playing now.
    var isMusicPlaying: Bool { otherAudio().isMusic }

    /// Decides how a play start treats other apps' audio, and sets the model's flags before the audio client is built
    /// or plays (`configureAudioPlaybackPolicy` copies them in). Runs before a new item's audio starts, from every entry
    /// point, and when the listener presses Play after a pause. Not on the resume after a Margin: that keeps the mode
    /// the item had. `newItem` is false for Play on the item already open. It never turns mixing on (#6018): a new item
    /// plays alone unless this start comes from the listener's own Play over music tap, and Play keeps an item the
    /// listener chose to mix mixed.
    @discardableResult
    func applyMusicMixDecision(at moment: String, newItem: Bool = true) -> MusicMixDecision {
        let decision = MusicMixDecision.decide(
            isNewItem: newItem,
            alreadyMixing: mixesWithOtherAudio,
            listenerJustChoseMixing: musicMix.isStartingOverMusic,
            isRecording: snapshot.isRecording,
            isFriendMarginPlaying: playingImportedCommentary != nil
        )
        switch decision {
        case .alone:
            resetMixWithOtherAudioForNewSession()
        case .overMusic, .unchanged:
            break
        }
        // Only for a listener who turned the switch on, so everyone else's event log doesn't fill with "alone".
        if showsMixWithOtherAudioOption {
            recordDeveloperDiagnostic(MusicMixDecision.eventKind, ["decision": decision.diagnostic, "at": moment])
        }
        return decision
    }

    /// The Show me sheet's "Play over music": the listener's positive control for this item, and the only call that turns
    /// mixing on (#6018). Turn the switch on, keep the tile, and play the item over the music, which was never stopped.
    /// The choice holds for this item until another item starts. A failed mixed activation leaves the item paused and
    /// the music untouched.
    func playOverMusic(lowers: Bool) {
        guard !musicMix.isStartingOverMusic else { return }
        musicMix.isStartingOverMusic = true
        defer { musicMix.isStartingOverMusic = false }
        musicMix.defaults.set(lowers, forKey: MusicMixPreferences.lowersMusicKey)
        if !showsMixWithOtherAudioOption {
            showsMixWithOtherAudioOption = true
            mixWithOtherAudioAvailabilityChanged()
        }
        recordMusicHint("accepted")
        guard !snapshot.status.isPlaybackActive else {
            // Already playing (a second tap after the first started it): apply the tile, start nothing more.
            if mixesWithOtherAudio { setLowersBackgroundAudio(lowers) }
            return
        }
        setMixesWithOtherAudio(true)
        guard mixesWithOtherAudio else { return }
        setLowersBackgroundAudio(lowers)
        recordDeveloperDiagnostic(MusicMixDecision.eventKind, ["decision": MusicMixDecision.overMusic(lowers: lowers).diagnostic, "at": "show_me"])
        // Through the usual Play, so the Terms, a held recording and a paused Margin's voice are handled as on any Play.
        if snapshot.sessionId == nil || snapshot.itemId != activeItemId { start() } else { resumePlayback() }
    }

    /// The Your music sheet's tiles: store the choice and apply it now.
    func chooseMusicLowered(_ lowers: Bool) {
        musicMix.defaults.set(lowers, forKey: MusicMixPreferences.lowersMusicKey)
        if mixesWithOtherAudio { setLowersBackgroundAudio(lowers) }
    }

    /// "Stop the music": this item plays alone now. A playing client re-activates its session without
    /// `.mixWithOthers`, which interrupts the other app as an exclusive start does; a paused one plays alone at the
    /// next Play, since a play start never mixes again by itself. The Settings switch stays on.
    func stopTheMusic() {
        guard mixesWithOtherAudio else { return }
        setMixesWithOtherAudio(false)
        guard !mixesWithOtherAudio else { return }
        recordDeveloperDiagnostic(MusicMixDecision.eventKind, ["decision": "alone", "at": "stop_the_music"])
    }

    func recordMusicHint(_ event: String) {
        recordDeveloperDiagnostic("music.hint", ["event": event])
    }
}
