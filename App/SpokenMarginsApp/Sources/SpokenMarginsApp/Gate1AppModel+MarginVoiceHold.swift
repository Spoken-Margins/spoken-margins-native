import Foundation
import SessionKit

/// The Margin voice that was playing when the listener recorded a Margin over it (#1672).
struct HeldMarginVoice: Equatable {
    enum Kind: Equatable { case moment, own, shared }
    let kind: Kind
    /// It was sounding, not paused by the listener, so it plays on after the save.
    let wasSounding: Bool
}

/// Pausing and recording over a Margin's voice, without losing it (#1672). A voice the listener pauses stays where it
/// stopped, and Add a Margin over a voice holds it the same way: it is paused and kept, the recording runs, and Save or
/// Cancel plays it on. The source stays paused at the Margin's place until the voice ends, and then follows as usual.
extension Gate1AppModel {
    var ownMarginVoiceIsPaused: Bool { marginVoicePlayer.ownIsPaused }

    /// Your own Margin, played from its detail, paused or played on in place. Nothing resumes the source.
    func setOwnMarginPaused(_ paused: Bool) {
        guard playingInterjectionAudioId != nil else { return }
        if !paused { sleepTimerFade.sourceHold.note(.listener(.resumedVoice)) } // (#6391)
        do {
            try marginVoicePlayer.setOwnPaused(paused)
        } catch {
            reportFailure(error, context: "Margin resume failed")
        }
    }

    /// Your own Margin's voice has the transport: Play and Pause act on it, as on a moment's voice or a shared
    /// Margin's. The source resumed over it (Lock Screen, headphones) keeps the transport, as it did (#1538).
    var ownMarginVoiceHasTransport: Bool {
        playingInterjectionAudioId != nil && !snapshot.status.isPlaybackActive
    }

    /// The voice `handOffPlayingMarginToRecording` paused and kept, while it is still there to play on.
    var heldMarginVoice: HeldMarginVoice? {
        guard let held = marginVoiceHeldForRecording, isStillPaused(held.kind) else { return nil }
        return held
    }

    private func isStillPaused(_ kind: HeldMarginVoice.Kind) -> Bool {
        switch kind {
        case .moment: marginMomentConductor.map { $0.isPlayingVoice && $0.isVoicePaused } ?? false
        case .own: playingInterjectionAudioId != nil && ownMarginVoiceIsPaused
        case .shared: playingImportedCommentary != nil && importedCommentaryIsPaused
        }
    }

    /// A Margin is recording over a held voice, or waiting on the microphone to. Play and Pause have nothing to act on
    /// until it is saved or cancelled.
    var marginVoiceIsHeldForRecording: Bool {
        // What a mark meant is recorded away from the source (#6854): nothing starts over the microphone.
        engine?.isAnsweringMark == true
            || (snapshot.isRecording || isRequestingRecordingPermission) && heldMarginVoice != nil
    }

    /// What sounds over the source, for `WrittenMarginStartPolicy` (#6414). A friend's Margin counts while it is up, even
    /// paused, as the pencil's refusal always did.
    var writtenMarginSounding: WrittenMarginStartPolicy.Sounding {
        if let playing = playingImportedCommentary { // first, as the pencil checked it before Skim
            let place: WrittenMarginStartPolicy.FriendsPlace
            if let itemId = playing.layer.itemId {
                if SharedMarginReplyPlace(playing.interjection) == nil { place = .none }
                else { place = itemId == snapshot.itemId ? .inPlayingItem : .inAnotherItem }
            } else {
                place = .notInLibrary
            }
            // An assistant's question on a stop is answered like a friend's Margin (#6345): only a stop with no question
            // answers no one (#5475).
            return .friendsMargin(isStop: playing.layer.isStopLayer && playing.interjection.decision == nil, place: place)
        }
        if snapshot.skimBridgeState != nil { return .skimSummary }
        if marginMomentConductor?.isPlayingVoice == true { return .marginMoment }
        if playingInterjectionAudioId != nil { return .ownMargin }
        return .source
    }

    /// A Margin was saved over your held own Margin: it doesn't play next when that Margin ends.
    func noteMarginRecordedOverHeldOwnMargin(_ stored: Interjection?) {
        guard let stored else { return }
        marginVoicePlayer.ownRecordedOverMarginIdentities.insert("\(stored.sessionId)::\(stored.id)")
    }

    /// The recording is over (saved, cancelled, or never started): the voice it held plays on from where it stopped.
    /// One the listener had paused themselves stays paused, for Play.
    func resumeHeldMarginVoice(_ held: HeldMarginVoice?) {
        marginVoiceHeldForRecording = nil
        guard let held else { return }
        if held.kind == .shared { setSharedVoiceTransport(heldForRecording: false) }
        guard held.wasSounding else { return }
        switch held.kind {
        case .moment: setMarginMomentVoicePaused(false)
        case .own: setOwnMarginPaused(false)
        case .shared: setImportedCommentaryPaused(false)
        }
    }

    /// Write instead over a voice Add a Margin held (#6777). The voice stays paused where it stopped, the source stays
    /// paused under it, and Save or Cancel of the written Margin plays it on, as after a spoken Margin. That is every
    /// voice: a friend's card, a Margin moment's (which is often a friend's) and your own. Keeping only the first left a
    /// friend's voice in a moment paused until Play.
    func keepHeldVoiceForWriting(_ held: HeldMarginVoice?) {
        guard let held else { return }
        marginCapture.voiceHeldForWriting = held
        noteHeldVoiceLine("marginReply.heldVoice", "keptForWriting:\(heldVoiceName(held.kind))")
    }

    /// Just before a written Margin's Save or Cancel over a held voice (#6777): the item stays paused, and a return the
    /// close owed (the item was playing, or an interruption's resume was handed to the Margin, #4831) goes to the voice,
    /// which plays the item when it ends. A moment plays it on by itself. Without this the close played the item, and the
    /// item playing stops a friend's voice (`snapshot` didSet), so the card went to "Your Margin is saved" and the voice
    /// was gone (Test Desk, #6768 at b6c972d0, step 6).
    func handItemReturnToHeldVoice(_ engine: SessionEngine) {
        guard let held = marginCapture.voiceHeldForWriting, isStillPaused(held.kind) else { return }
        let owed = engine.keepItemPausedWhenWrittenCaptureCloses()
        noteHeldVoiceLine("marginReply.heldVoiceItem", owed ? "returnGivenToVoice" : "nothingOwed")
        if owed, held.kind != .moment { sharedMarginReturn.voiceStarted(returnToSource: true) }
    }

    /// The written Margin is done: the voice it kept plays on from where it stopped (one the listener had paused stays
    /// paused, for Play), and the source follows it when it ends, as the voice's own return claim says.
    func playOnVoiceHeldForWriting() {
        guard let held = marginCapture.voiceHeldForWriting else { return }
        marginCapture.voiceHeldForWriting = nil
        guard isStillPaused(held.kind) else {
            noteHeldVoiceLine("marginReply.heldVoice", "goneBeforeWritingEnded")
            return
        }
        noteHeldVoiceLine("marginReply.heldVoice", "playedOn:\(heldVoiceName(held.kind))")
        let before = marginVoicePlayer.sharedClockLine
        resumeHeldMarginVoice(held)
        guard held.kind == .shared, let playing = playingImportedCommentary else { return }
        noteHeldVoiceLine("sharedVoice.playedOnAt", "\(before) -> \(marginVoicePlayer.sharedClockLine) \(SharedCardClock.now)")
        // Half a second on, whether it really plays: the clock moving and the rate (#6777, desk step 6).
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, self.playingImportedCommentary?.id == playing.id else { return }
            self.noteHeldVoiceLine("sharedVoice.halfSecondOn", "\(self.marginVoicePlayer.sharedClockLine) \(SharedCardClock.now)")
        }
    }

    private func heldVoiceName(_ kind: HeldMarginVoice.Kind) -> String {
        switch kind {
        case .shared: playingImportedCommentary?.id ?? "shared"
        case .moment: "moment"
        case .own: "own"
        }
    }

    /// The system transport while a shared voice is held for a recording: it belongs to the recording, so a headphone
    /// click or Lock Screen Play/Pause saves the Margin (#1030) as it did when Add a Margin stopped the voice. The
    /// voice takes it back when it plays on. `stopInterjectionAudioPlayback` gives the same back when the voice is let go.
    private func setSharedVoiceTransport(heldForRecording: Bool) {
        guard !mixesWithOtherAudio else { return }
        if heldForRecording { marginVoicePlayer.endRemoteControls() } else { marginVoicePlayer.installSharedRemoteControls() }
        (sessionAudioPlaybackClient ?? audioPlaybackClientOverride)?.setRemoteCommandHandlingEnabled(heldForRecording)
        gate2CompactControls.setNowPlayingEnabled(heldForRecording)
    }

    /// #866: Add Margin while a Margin plays records straight away. The voice pauses where it is (#1672) and the source
    /// moves to the playing Margin's place so the new Margin is anchored there. False when that move failed: nothing
    /// records, rather than recording at the wrong place.
    func handOffPlayingMarginToRecording() -> Bool {
        let prior = heldMarginVoice // a second tap before recording starts finds the voice already held; a marker left by an earlier recording doesn't count
        marginVoiceHeldForRecording = nil
        func held(_ kind: HeldMarginVoice.Kind, paused: Bool) -> HeldMarginVoice {
            HeldMarginVoice(kind: kind, wasSounding: isRequestingRecordingPermission && prior?.kind == kind ? prior?.wasSounding ?? !paused : !paused)
        }
        let handoff: MarginCaptureHandoff
        if let prompt = playingImportedCommentary {
            handoff = MarginCaptureHandoff(sharedMargin: prompt.interjection, itemId: prompt.layer.itemId)
            sharedMarginOffers.markAnnounced(prompt.id) // the rejoin mustn't offer it again
            if importedCommentaryPhase.isFailed {
                stopImportedCommentaryPlayback(resumeSource: false) // nothing sounds to keep
            } else {
                marginVoiceHeldForRecording = held(.shared, paused: importedCommentaryIsPaused)
                setImportedCommentaryPaused(true)
                noteHeldVoiceLine("sharedVoice.heldAt", "\(marginVoicePlayer.sharedClockLine) \(SharedCardClock.now)") // #6777
                setSharedVoiceTransport(heldForRecording: true)
            }
        } else if let conductor = marginMomentConductor, conductor.isPlayingVoice {
            handoff = MarginCaptureHandoff(moment: conductor.sequence)
            marginVoiceHeldForRecording = held(.moment, paused: conductor.isVoicePaused)
            conductor.setVoicePaused(true)
        } else if let playingID = playingInterjectionAudioId {
            // Your own Margin heard from its detail: it sits where it was recorded.
            let margin = playingInterjectionAudioSessionID.flatMap { try? store?.loadInterjections(sessionId: $0) }?.first { $0.id == playingID }
            handoff = margin.map { MarginCaptureHandoff(localMargin: $0) } ?? MarginCaptureHandoff(itemId: nil, place: nil)
            if ownMarginVoiceHasTransport {
                marginVoiceHeldForRecording = held(.own, paused: ownMarginVoiceIsPaused)
                setOwnMarginPaused(true)
            } else {
                stopInterjectionAudioPlayback() // the source was resumed over it (#1538): Save and Cancel put the source back, not the Margin
            }
        } else {
            return true
        }
        let move = handoff.sourceMove(from: snapshot)
        diagnostics["marginCaptureHandoff"] = String(describing: move)
        let moved: Bool
        switch move {
        case .stay: return true
        case .seekMedia(let ms): moved = seekMedia(toMediaTimeMs: ms)
        case .seekText(let charOffset): moved = seekText(toCharOffset: charOffset)
        }
        if !moved {
            resumeHeldMarginVoice(heldMarginVoice) // nothing records, so the Margin plays on
            reportFailure("Couldn't go back to that Margin's place, so no Margin was started. Tap Add Margin again to record where the source is.")
        }
        return moved
    }
}
