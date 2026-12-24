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
    /// The player's Mix toggle (#6326): the listener's choice for one item, kept in `mixChoice`, the one place Mix lives; the
    /// player reads it back for the item it shows. On the item whose session is open it mixes that session now and the
    /// choice belongs to it: it survives pause and Play, and ends with the session. On any other item it waits and applies
    /// to that item's next session only; it leaves every other item's choice as it was.
    func chooseMix(_ enabled: Bool, forItem itemId: String) {
        guard !snapshot.isRecording else { return }
        let isOpenSession = snapshot.sessionId != nil && snapshot.itemId == itemId
        guard enabled else {
            mixChoice.withdraw(itemId: itemId)
            if isOpenSession, mixesWithOtherAudio { setMixesWithOtherAudio(false) }
            return
        }
        guard showsMixWithOtherAudioOption else {
            reportFailure("Enable Mix with Other Audio in Settings before using it for a listening session.")
            return
        }
        guard isOpenSession, let sessionId = snapshot.sessionId else {
            mixChoice.arm(itemId: itemId)
            return
        }
        if !mixesWithOtherAudio { setMixesWithOtherAudio(true) }
        // A mix that couldn't be applied isn't the listener's choice, so the toggle doesn't claim it.
        if mixesWithOtherAudio { mixChoice.bindToLive(itemId: itemId, sessionId: sessionId) } else { mixChoice.withdraw(itemId: itemId) }
    }

    /// Called when the open session changes: a starting item's new session takes its choice, and a session that is no longer
    /// open ends its.
    func mixSessionChanged() {
        var next = mixChoice
        next.sessionChanged(openItemId: snapshot.itemId, openSessionId: snapshot.sessionId)
        if next != mixChoice { mixChoice = next }
    }

    /// Decides how a play start treats other apps' audio, and sets the model's flags before the audio client is built
    /// or plays (`configureAudioPlaybackPolicy` copies them in). Runs before an item's audio starts, from every entry
    /// point, and when the listener presses Play after a pause. Not on the resume after a Margin: that keeps the mode
    /// the item had. `newItem` is true when a new session starts and false for Play on the open session. `itemId` is the
    /// item that starts.
    ///
    /// The one place a start decides (#6326): a session the listener tapped Mix for mixes: a tap made for the item before
    /// it started, or the open session's own choice on Play after a pause. Any other session starts alone, a replay of a
    /// finished item included, so Mix never carries over (#6018). Starting or resuming an item never changes another
    /// item's waiting tap.
    @discardableResult
    func applyMusicMixDecision(at moment: String, newItem: Bool = true, itemId: String?) -> MusicMixDecision {
        let decision = MusicMixDecision.decide(
            isNewItem: newItem,
            alreadyMixing: mixesWithOtherAudio,
            listenerChoseMixForThisItem: mixChoice.choosesMix(for: itemId, isNewSession: newItem),
            isRecording: snapshot.isRecording,
            isFriendMarginPlaying: playingImportedCommentary != nil
        )
        switch decision {
        case .alone:
            resetMixWithOtherAudioForNewSession()
            if newItem { mixChoice.began(itemId: itemId, mixing: false, openSessionId: snapshot.sessionId) }
        case .mixed:
            if !mixesWithOtherAudio { setMixesWithOtherAudio(true) }
            if newItem {
                mixChoice.began(itemId: itemId, mixing: mixesWithOtherAudio, openSessionId: snapshot.sessionId)
            } else {
                mixChoice.resumed(itemId: itemId, mixing: mixesWithOtherAudio, openSessionId: snapshot.sessionId)
            }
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
