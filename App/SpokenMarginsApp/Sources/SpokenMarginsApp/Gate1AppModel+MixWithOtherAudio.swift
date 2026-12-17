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

/// Mixing Spoken Margins with other apps' audio (#1022): armed by Settings' "Show “Mix with Other Audio”", then turned
/// on for one item with the player's Mix toggle, and never started any other way (#6018, restored by #6326).
/// `showsMixWithOtherAudioOption` is the Settings switch; `mixesWithOtherAudio` and `lowersBackgroundAudio` are what
/// the playing item does now.
extension Gate1AppModel {
    func mixWithOtherAudioAvailabilityChanged() {
        UserDefaults.standard.set(
            showsMixWithOtherAudioOption,
            forKey: Self.showsMixWithOtherAudioOptionKey
        )
        if !showsMixWithOtherAudioOption {
            mixChoice.clear()
            if mixesWithOtherAudio { setMixesWithOtherAudio(false) }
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
            reportFailure("Enable Mix with Other Audio in Settings before using it for a listening session.")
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

extension Gate1AppModel {
    /// The player's Mix toggle (#6326): records that the listener wants this item mixed, or not, in `mixChoice`, the one
    /// place Mix lives; the player reads it back for the item it shows. A tap before the item starts, while another item
    /// plays, or on a finished item lands on that item, leaves every other item's choice as it was, and is applied by
    /// the item's next start (`applyMusicMixDecision`). Only the item that holds the live session changes the audio now.
    func chooseMix(_ enabled: Bool, forItem itemId: String) {
        guard !snapshot.isRecording else { return }
        if enabled {
            guard showsMixWithOtherAudioOption else {
                reportFailure("Enable Mix with Other Audio in Settings before using it for a listening session.")
                return
            }
            mixChoice.choose(itemId: itemId)
        } else {
            mixChoice.withdraw(itemId: itemId)
        }
        if snapshot.sessionId != nil, snapshot.itemId == itemId, mixesWithOtherAudio != enabled {
            setMixesWithOtherAudio(enabled)
            // A mix that couldn't be applied now isn't the listener's choice any more, so the toggle doesn't claim it.
            if enabled, !mixesWithOtherAudio { mixChoice.withdraw(itemId: itemId) }
        }
    }

    /// Decides how a play start treats other apps' audio, and sets the model's flags before the audio client is built
    /// or plays (`configureAudioPlaybackPolicy` copies them in). Runs before an item's audio starts, from every entry
    /// point, and when the listener presses Play after a pause. Not on the resume after a Margin: that keeps the mode
    /// the item had. `newItem` is false for Play on the item already open. `itemId` is the item that starts.
    ///
    /// The one place a start decides (#6326): an item the listener tapped Mix for mixes, whether it is new, replayed after
    /// it finished, or resumed; any other item plays alone, so Mix never carries over to it (#6018). Starting, resuming or
    /// opening an item never changes another item's choice: the choices live in `mixChoice` and end only by the listener's
    /// tap for that item, Settings turning the switch off, or a relaunch.
    @discardableResult
    func applyMusicMixDecision(at moment: String, newItem: Bool = true, itemId: String?) -> MusicMixDecision {
        let decision = MusicMixDecision.decide(
            isNewItem: newItem,
            alreadyMixing: mixesWithOtherAudio,
            listenerChoseMixForThisItem: mixChoice.applies(to: itemId),
            isRecording: snapshot.isRecording,
            isFriendMarginPlaying: playingImportedCommentary != nil
        )
        switch decision {
        case .alone:
            // Plays alone and takes back the Lock Screen controls. Other items' choices are theirs: no route that starts or
            // resumes this item touches them.
            resetMixWithOtherAudioForNewSession()
        case .mixed:
            if !mixesWithOtherAudio { setMixesWithOtherAudio(true) }
            // A mix that couldn't be applied isn't claimed for this item; no other item's choice changes.
            if !mixesWithOtherAudio, let itemId { mixChoice.withdraw(itemId: itemId) }
        case .unchanged:
            break
        }
        // Only for a listener who turned the switch on, so everyone else's event log doesn't fill with "alone".
        if showsMixWithOtherAudioOption {
            recordDeveloperDiagnostic(MusicMixDecision.eventKind, ["decision": decision.diagnostic, "at": moment])
        }
        return decision
    }
}
