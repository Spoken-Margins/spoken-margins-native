import Foundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence
#if canImport(AVFoundation)
import AVFoundation
#endif

/// Own and shared Margin voice playback, prompts and source return. Moved out of `Gate1AppModel.swift` unchanged (#987).
/// The transport (player, poll, chime, system transport, health) is `MarginVoicePlayer` (#993); what stays here is the
/// orchestration around it, in the order it always ran: pausing and resuming the source, the return claim, offers,
/// the autoplay task, heard persistence, and the hand-off of system transport.
extension Gate1AppModel {
    /// The voice player's published state, as the model's own names. The player holds the canonical values.
    var playingImportedCommentary: ImportedCommentaryPrompt? { marginVoicePlayer.sharedMargin }
    var importedCommentaryIsPaused: Bool { marginVoicePlayer.sharedIsPaused }
    /// What the shared Margin's voice is really doing (#941), judged from the player, not from the request to play.
    var importedCommentaryPhase: SharedMarginPlaybackPhase { marginVoicePlayer.sharedPhase }
    var playingInterjectionAudioId: String? { marginVoicePlayer.ownMarginID }
    var playingInterjectionAudioSessionID: String? { marginVoicePlayer.ownMarginSessionID }
    var playingInterjectionAudioRate: Double { marginVoicePlayer.rate }

    func isPlayingInterjectionAudio(_ interjection: Interjection) -> Bool {
        marginVoicePlayer.isPlayingOwn(interjection)
    }

    func toggleInterjectionAudioPlayback(_ interjection: Interjection) {
        #if canImport(AVFoundation)
        guard interjection.captureKind != .written else { return }
        sleepTimerFade.sourceHold.note(.listener(.startedMargin)) // only the listener's tap lands here (#6391)
        if isPlayingInterjectionAudio(interjection) {
            stopInterjectionAudioPlayback()
            reportConfirmation("Stopped playing your Margin.")
            return
        }
        guard let audioPath = interjection.audioPath,
              let url = resolvedInterjectionAudioURL(for: audioPath),
              FileManager.default.fileExists(atPath: url.path) else {
            reportFailure("This Margin's audio is unavailable.")
            return
        }
        // A moment's voice that has the floor stops first (#1671); the item it was holding paused carries on after.
        let cutMomentVoice = endMarginMomentVoiceIfPlaying()
        // The source comes back when this Margin ends if playing it is what paused it (#1538); read before the pause.
        // A voice that is already playing (another of your Margins, or a shared one) holds the promise made for it.
        let returnsSource = snapshot.status.isPlaybackActive || sharedMarginReturn.heldByVoice || cutMomentVoice
        if snapshot.status.isPlaybackActive {
            pause()
        }
        stopInterjectionAudioPlayback()
        do {
            try marginVoicePlayer.startOwn(
                interjection,
                url: { leveledMarginURL(url, itemId: interjection.itemId, anchorMediaTimeMs: interjection.anchor.mediaTimeMs) },
                rate: Self.marginPlaybackRate(itemPlaybackRate: snapshot.playbackRate)
            )
            recordMarginVoiceRate("own")
            recordMarginVoiceEvent("start", player: "own") // after the start call, so a start that throws logs no start
            sharedMarginReturn.voiceStarted(returnToSource: returnsSource)
            reportConfirmation("Playing your Margin.")
        } catch {
            stopInterjectionAudioPlayback()
            reportFailure(error, context: "Margin playback failed")
        }
        #else
        reportFailure("Margin playback is unavailable on this device.")
        #endif
    }

    /// While your own Margin plays, the source is the Margin's to bring back only if it stays paused. The listener
    /// resuming it (Lock Screen, headphones) or a sleep timer ending the listening takes it out of the voice's hands (#1538).
    func releaseOwnMarginReturn() {
        guard playingInterjectionAudioId != nil else { return }
        sharedMarginReturn.voiceStopped()
    }

    func stopInterjectionAudioPlayback() {
        let hadImportedMargin = playingImportedCommentary != nil
        if hadImportedMargin { marginCapture.sharedMarginEnded() }
        if hadImportedMargin { recordMarginVoiceEvent("stop", player: "shared") }
        else if playingInterjectionAudioId != nil { recordMarginVoiceEvent("stop", player: "own") }
        marginVoicePlayer.resetSharedState()
        sharedMarginReturn.voiceStopped()
        if hadImportedMargin {
            marginVoicePlayer.endRemoteControls()
            (sessionAudioPlaybackClient ?? audioPlaybackClientOverride)?.setRemoteCommandHandlingEnabled(!mixesWithOtherAudio)
            gate2CompactControls.setNowPlayingEnabled(!mixesWithOtherAudio)
        }
        marginVoicePlayer.releasePlayer()
    }

    /// `byListener` is false only for the card's own auto-play, which carries on playback already under way, so a sleep
    /// timer that ended keeps its hold; the listener's Listen ends it (#6391).
    func listenToPendingImportedCommentary(byListener: Bool = true) {
        guard let prompt = pendingImportedCommentary else { return }
        sleepTimerFade.sourceHold.note(byListener ? .listener(.startedMargin) : .automaticVoiceStarted)
        listenToImportedCommentary(prompt)
    }

    func dismissPendingImportedCommentary() {
        guard let dismissed = pendingImportedCommentary else { return }
        WrittenMarginReadings.skipped(dismissed) // a reading still being made for it stops (#3391)
        importedCommentaryAutoPlayTask?.cancel()
        importedCommentaryAutoPlayTask = nil
        pendingImportedCommentary = nil
        diagnostics["sharedCard.left"] = "\(dismissed.id) \(SharedCardClock.now)" // with sharedCard.armed: how long it stayed (#6350)
        let returnsSource = sharedMarginReturn.promptDismissed()
        if returnsSource, snapshot.status == .paused {
            resumePlayback(returningFromMargin: true)
        }
    }

    /// A play-from in a podcast's transcript goes back to friends' Margins (#6804): a card waiting on screen gives way
    /// (it would keep the next one from being offered), and Margins already heard are offered again when crossed.
    func offerFriendMarginsAgain(_ interjectionIDs: [String]) {
        // The Margin whose card gives way was never heard or skipped by the listener, so it is offered again too.
        let waiting = pendingImportedCommentary?.interjection.id
        dismissPendingImportedCommentary()
        sharedMarginOffers.markUnannounced(Set(interjectionIDs + (waiting.map { [$0] } ?? [])))
    }

    /// The listener skipped the card: it goes, and the next Margin that waits for the end is offered (#4347).
    func skipPendingImportedCommentary() {
        dismissPendingImportedCommentary()
        offerNextMarginWaitingForTheEnd()
    }

    /// The episode has ended and no tick will come: the Margins that wait for the end are offered one after another,
    /// the next one when the one before has been heard or skipped (#4347). `SharedMarginOfferQueue` decides whether
    /// anything is due; this only says whether the slot is free.
    ///
    /// Called only where the listener is done with a Margin and stays at the end: its voice ending
    /// (`marginVoiceSharedPlaybackEnded`), Return to source, the card's own Skip and the card timing out. Never from
    /// `stopImportedCommentaryPlayback` or `dismissPendingImportedCommentary` themselves: more than a dozen callers
    /// use those to clear the slot before hiding a sender, going to a Skim stop, replying or jumping, and a Margin
    /// offered then would be one the listener didn't ask for (a hidden friend's) or one lost on the way (#4347 audit).
    func offerNextMarginWaitingForTheEnd() {
        let slotIsFree = pendingImportedCommentary == nil && playingImportedCommentary == nil && !snapshot.isRecording
            && marginMomentConductor?.sequence.isReview != true && marginMomentConductor?.isPlayingVoice != true
        guard let prompt = sharedMarginOffers.nextWaitingAtEpisodeEnd(
            snapshot: snapshot, selectedItemID: selectedItem.id, slotIsFree: slotIsFree,
            offerable: importedCommentaryPrompts(includeAnnounced: true).filter { $0.layer.revealMode != .fresh }
        ) else { return }
        presentImportedCommentaryPrompt(prompt, sourceWasPlaying: false)
    }

    func listenToImportedCommentary(layerID: String, interjectionID: String) {
        endQuietListenOnExplicitStart(itemId: selectedItem.id) // a tapped Shared Margin row turns Margins back on (#5689)
        guard let layer = selectedItem.importedCommentaryLayers.first(where: { $0.id == layerID }),
              let records = selectedItem.importedCommentaryInterjections[layerID],
              let offset = records.firstIndex(where: { $0.id == interjectionID }) else { return }
        listenToImportedCommentary(ImportedCommentaryPrompt(
            layer: layer,
            interjection: records[offset],
            index: offset + 1,
            count: records.count,
            durationMs: selectedItem.mediaDurationMs
        ))
    }

    func returnToSourceFromImportedCommentary() {
        sleepTimerFade.sourceHold.note(.listener(.leftVoice)) // the listener asked for the source: a sleep timer's hold doesn't keep it (#6391)
        stopImportedCommentaryPlayback(resumeSource: true)
        offerNextMarginWaitingForTheEnd()
    }

    func listenToImportedCommentary(_ prompt: ImportedCommentaryPrompt) {
        sharedMarginOffers.remove(id: prompt.id)
        #if canImport(AVFoundation)
        // A written Margin's reading is its audio once rendered (#3365): the rest of this runs as for a voice Margin.
        let audio = WrittenMarginReadings.audio(for: prompt.interjection, in: prompt.layer, voiceFile: resolvedApplicationSupportAssetURL(for:))
        let audioURL: URL
        switch audio {
        case .voiceFile(let url), .readingReady(_, let url): audioURL = url
        case .readingRendering: return WrittenMarginReadings.waitThenListen(prompt, model: self) // not rendered yet
        case .cannotBeRead:
            reportFailure(SharedMarginAudio.unavailableWords(for: prompt.interjection))
            skipPendingImportedCommentary() // finished with, and the listener stays: the next waiting Margin is offered (#4347)
            return
        }
        importedCommentaryAutoPlayTask?.cancel()
        importedCommentaryAutoPlayTask = nil
        let cutMomentVoice = endMarginMomentVoiceIfPlaying() // one Margin voice at a time (#1671)
        let returnsSourceAfterVoice = sharedMarginReturn.listenRequested(
            sourceIsPlaying: snapshot.status.isPlaybackActive || cutMomentVoice,
            voiceIsPlaying: playingImportedCommentary != nil
        )
        if snapshot.status.isPlaybackActive { pause() }
        stopInterjectionAudioPlayback()
        sharedMarginReturn.voiceStarted(returnToSource: returnsSourceAfterVoice)
        do {
            try marginVoicePlayer.prepareShared(
                prompt,
                url: { leveledMarginURL(audioURL, itemId: prompt.layer.itemId, anchorMediaTimeMs: prompt.interjection.resolution.localMediaTimeMs) },
                rate: Self.marginPlaybackRate(itemPlaybackRate: snapshot.playbackRate),
                mixesWithOtherAudio: mixesWithOtherAudio,
                lowersBackgroundAudio: lowersBackgroundAudio,
                mixedPlaybackVolume: mixedPlaybackVolume
            )
            recordMarginVoiceEvent("start", player: "shared") // after the start call, so a start that throws logs no start
            if let itemId = prompt.layer.itemId {
                if let draft = MarginReplyDraft(parent: prompt.interjection, in: prompt.layer, siblings: decisionSiblings(prompt.layer)) {
                    marginCapture.sharedMarginBegan(draft, itemId: itemId) // a Margin recorded over it answers it (#473)
                } else {
                    marginCapture.forgetSharedReply() // a stop answers nothing (#5475), nor does the Margin before it
                }
            }
            pendingImportedCommentary = nil
            (sessionAudioPlaybackClient ?? audioPlaybackClientOverride)?.setRemoteCommandHandlingEnabled(false)
            gate2CompactControls.setNowPlayingEnabled(false)
            gate2CompactControls.endLiveActivities()
            marginVoicePlayer.beginShared(installRemoteControls: !mixesWithOtherAudio)
            recordMarginVoiceRate("shared")
        } catch {
            stopImportedCommentaryPlayback(resumeSource: false)
            reportFailure(error, context: "Shared Margin playback failed")
            offerNextMarginWaitingForTheEnd() // as above: a Margin that can't play is finished with (#4347)
        }
        #else
        reportFailure("Shared Margin playback is unavailable on this device.")
        #endif
    }

    /// Its voice has played 5 s, or to its end if shorter (#5701), so the shared Margin is no longer new to this listener (#469). The screen shows it as
    /// heard at once; the row is written off the main thread (#2509), and the screen takes the stored copy when the
    /// write lands. A failed write is read back, so the screen never keeps a mark the store doesn't have.
    /// The write runs at the listener's priority, not `.utility`: it follows their own playback, and on the test lane a
    /// `.utility` write queued behind other background work missed a 10 s wait while a source played (#3195).
    func markSharedMarginHeard(_ margin: ImportedCommentaryInterjection) {
        guard margin.isNewToListener, let store else { return }
        let shown = SharedMarginHearing.heard(margin, at: Date())
        showSharedMarginHeard(shown)
        Task { [weak self] in
            let written: Result<ImportedCommentaryInterjection?, Error>
            do {
                written = .success(try await StoreReader(store).read(priority: .userInitiated) {
                    try $0.markImportedCommentaryInterjectionHeard(id: shown.id, at: shown.firstHeardAt ?? Date())
                })
            } catch {
                written = .failure(error)
            }
            guard let self else { return }
            hangTelemetry.labels.scoped("sharedMarginHeard") {
                switch written {
                case .success(let stored): sharedMarginHeardWritten(stored)
                case .failure(let error): sharedMarginHeardFailed(shown.id, error)
                }
            }
        }
    }

    /// Also shows a Margin whose words this phone wrote out (#6155): any stored copy of a shared Margin.
    func showSharedMarginHeard(_ heard: ImportedCommentaryInterjection) {
        // A reading that started before the listener turned reading off carries the older copy; their choice stays (#3427).
        var heard = heard
        if heard.listenerReadAloud == nil {
            heard.listenerReadAloud = selectedItem.importedCommentaryInterjections[heard.layerId]?.first { $0.id == heard.id }?.listenerReadAloud
        }
        selectedItem.importedCommentaryInterjections = SharedMarginHearing.replacing(heard, in: selectedItem.importedCommentaryInterjections)
        noteMarginRowsChanged(forItem: sharedMarginRows.first { $0.interjection.id == heard.id }?.layer.itemId)
        sharedMarginRows = sharedMarginRows.map { $0.interjection.id == heard.id ? SharedMarginRow(interjection: heard, layer: $0.layer, itemTitle: $0.itemTitle, placement: $0.placement) : $0 }
    }

    /// The write landed. Showing the stored copy again also stops a Margin rows read that began before the write from
    /// leaving the old "new" mark on the screen (`noteMarginRowsChanged` makes a read in flight read again).
    private func sharedMarginHeardWritten(_ stored: ImportedCommentaryInterjection?) {
        guard let stored else { return } // the Margin is gone; whatever removed it refreshed the screen
        showSharedMarginHeard(stored)
    }

    private func sharedMarginHeardFailed(_ marginId: String, _ error: Error) {
        diagnostics["sharedMarginHeard:\(marginId)"] = "failed:\(SafeErrorText.describe(error))"
        refreshSelectedItemInBackground()
        refreshMarginRowsInBackground()
    }

    func stopImportedCommentaryPlayback(resumeSource: Bool, file: StaticString = #fileID, line: UInt = #line) {
        // Who stopped a friend's voice, and the item's state then (#6777): a voice gone from the card can be traced to one call.
        if let playing = playingImportedCommentary {
            noteHeldVoiceLine("sharedVoice.stopped", "\(playing.id) by \(file):\(line) source:\(snapshot.status.rawValue) \(SharedCardClock.now)")
        }
        if marginVoiceHeldForRecording?.kind == .shared { marginVoiceHeldForRecording = nil } // nothing is held once the voice is gone (#1672)
        marginCapture.voiceHeldForWriting = nil // nor kept for after a written Margin (#6777)
        let returnsSource = sharedMarginReturn.returnsSourceWhenVoiceEnds(resumeSource: resumeSource)
        stopInterjectionAudioPlayback()
        marginVoicePlayer.forgetSharedMargin()
        sharedMarginReturn.voiceStopped()
        if returnsSource, snapshot.status == .paused { resumePlayback(returningFromMargin: true) }
    }

    func reconcileImportedCommentary(previous: SessionSnapshot, current: SessionSnapshot) {
        noteSharedMarginsReached(previous: previous, current: current) // before an offer below starts a voice and the memory with it (#6350)
        // Margins crossed together are offered one after another (#918). None is offered over a review of new
        // Margins (#474): its lead-ins cross Margins already heard, and an offer would pause the review.
        let nothingElseIsGoing = playingImportedCommentary == nil
            && marginMomentConductor?.sequence.isReview != true
            && marginMomentConductor?.isPlayingVoice != true // a moment's voice is not cut mid-sentence (#1671)
        // A tone-only card with no timer (VoiceOver or Switch Control) gives way to a Margin the source just crossed,
        // and to nothing else (#3720). Read before the queue is modified: the call below holds the queue.
        let toneOnlyCardID = sharedMarginOffers.toneOnlyCardID
        let cardWithNoTimerIsUp = pendingImportedCommentary != nil && pendingImportedCommentary?.id == toneOnlyCardID
        let canOffer = pendingImportedCommentary == nil && nothingElseIsGoing
        let canReplaceCard = cardWithNoTimerIsUp && nothingElseIsGoing
        if !canOffer, !canReplaceCard { noteSharedMarginsCrossedWhileSlotBusy(previous: previous, current: current) }
        // Margins off for this listen (#5689): nothing is offered, so nothing plays, sounds or rises at a Margin.
        guard let prompt = quietListen.offer(
            &sharedMarginOffers, now: Date(), previous: previous, current: current, selectedItemID: selectedItem.id,
            canOffer: canOffer,
            canReplaceCard: canReplaceCard,
            prompts: importedCommentaryPrompts(includeAnnounced: true) + stopCrossingPrompts(previous: previous, current: current)
        ) else { return }
        if cardWithNoTimerIsUp { dismissPendingImportedCommentary() } // the same clean-up as a timed card going away
        presentImportedCommentaryPrompt(prompt, sourceWasPlaying: current.status.isPlaybackActive)
    }

    /// The open item's stops the source can reach in this tick (owner, 2026-12-18): read aloud there with Autoplay on, a
    /// tone and the card with it off. Only in play: a seek or a Skim jump past stops offers none of them, and the stop
    /// the listener just went to keeps its own card. `StopCues` holds the rules.
    private func stopCrossingPrompts(previous: SessionSnapshot, current: SessionSnapshot) -> [ImportedCommentaryPrompt] {
        guard !SharedMarginOfferQueue.isPlayheadJump(previous: previous, current: current) else { return [] }
        return StopCues.crossingPrompts(
            layers: selectedItem.importedCommentaryLayers, recordsByLayerID: selectedItem.importedCommentaryInterjections,
            durationMs: selectedItem.mediaDurationMs, excluding: silentMarginLanding?.marginId)
    }

    /// Puts a shared Margin to the listener. With auto-play on (`guided`) the episode pauses, a tone sounds and the
    /// Margin plays. With it off the tone sounds and the episode plays on; the card stays up for a few seconds so one
    /// tap hears the Margin (owner's call on #3059). A Margin the listener jumped to waits for them with the episode
    /// paused, as before. What each case does is `SharedMarginPromptStyle`.
    private func presentImportedCommentaryPrompt(
        _ prompt: ImportedCommentaryPrompt,
        sourceWasPlaying: Bool,
        arrival: SharedMarginPromptStyle.Arrival = .crossed
    ) {
        let style = SharedMarginPromptStyle.style(
            revealMode: effectiveRevealMode(prompt), arrival: arrival, assistiveTechnologyRunning: AssistiveTechnology.isRunning)
        FeedbackBannerHold.marginCard.setTouched(false) // a touch on the card before can't carry over; focus stays where it is
        sharedMarginOffers.toneOnlyCardID = style.isToneOnly && style.expiresAfterMs == nil ? prompt.id : nil
        sharedMarginOffers.pendingCardStyle = style
        let pausesSource = sourceWasPlaying && style.pausesSource
        sharedMarginReturn.promptShown(sourceWasPlaying: pausesSource)
        if pausesSource, snapshot.status.isPlaybackActive { pause() }
        if !prompt.layer.isMuted { playImportedCommentaryCue() }
        silentMarginLanding = nil // a Margin that sounds, or waits to, takes the silent one's card (#4934)
        noteStopTrailCrossing(prompt.interjection.id) // a trail stop's card counts the trail (#5872)
        pendingImportedCommentary = prompt
        markDecisionReached(prompt.interjection) // an assistant's question on the card is met: its default stands (#6345)
        armCardTimer(prompt, style: style)
    }

    /// A card a Margin held while it was made gets its own timer back (#6350).
    func rearmPendingCard(_ prompt: ImportedCommentaryPrompt, style: SharedMarginPromptStyle) {
        guard pendingImportedCommentary?.id == prompt.id else { return }
        armCardTimer(prompt, style: style)
    }

    /// The source reached shared Margins' places (#6350): the Margin heard before them is no longer the one a new Margin
    /// answers. Every tick, and the tap's own pause, which no tick sees. Reads nothing unless a Margin was heard.
    func noteSharedMarginsReached(previous: SessionSnapshot, current: SessionSnapshot) {
        guard let itemId = current.itemId, itemId == selectedItem.id,
              marginCapture.sharedReplyMemory.reply(forItem: itemId, at: Date()) != nil else { return }
        let reached = SharedMarginPrompts.crossed(prompts: importedCommentaryPrompts(includeAnnounced: true), previous: previous, current: current)
        if !reached.isEmpty { marginCapture.sourceReached(reached) }
    }

    /// The card's auto-play delay, or a tone-only card's time to be tapped: one task for both.
    private func armCardTimer(_ prompt: ImportedCommentaryPrompt, style: SharedMarginPromptStyle) {
        importedCommentaryAutoPlayTask?.cancel()
        importedCommentaryAutoPlayTask = nil
        let autoPlays = style.autoPlayAfterMs != nil
        diagnostics["sharedCard.armed"] = "\(prompt.id) \(style.autoPlayAfterMs.map { "plays:\($0)" } ?? style.expiresAfterMs.map { "expires:\($0)" } ?? "waits") \(SharedCardClock.now)"
        if let waitMs = style.autoPlayAfterMs ?? style.expiresAfterMs {
            importedCommentaryAutoPlayTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(waitMs))
                guard !Task.isCancelled, let self,
                      self.pendingImportedCommentary?.id == prompt.id else { return }
                if autoPlays {
                    // A Margin started in the auto-play's moment owns the sound: the friend's voice never starts over the
                    // recording. The Margin holds the card and gives it back when it is done (#6350).
                    guard !self.recordingNavigationIsLocked else {
                        // Not a silent return: the Margin being started holds the card, so its end settles it (#6350 audit).
                        self.holdPendingCardForCapture()
                        return
                    }
                    self.hangTelemetry.labels.scoped("importedCommentaryAutoPlay") { self.listenToPendingImportedCommentary(byListener: false) }
                } else {
                    // A listener still touching the card, or with focus on it, keeps it (#3720).
                    try? await FeedbackBannerHold.marginCard.waitWhileHeld()
                    guard !Task.isCancelled, self.pendingImportedCommentary?.id == prompt.id else { return }
                    self.diagnostics["sharedCard.expired"] = "\(prompt.id) \(SharedCardClock.now)"
                    self.skipPendingImportedCommentary()
                }
            }
        }
    }

    /// The friend Margins that can play now: the open page's, and only while that page is the loaded item. Every playback
    /// control that picks the next Margin reads this (the crossing, the Lock Screen's "Next Margin", the pinned card, Skim).
    /// An import or a tap can open another item's page over the loaded one, and its Margin then played over that item's
    /// clock and counted as heard (#5701). A "Listen" tap on one Margin's card doesn't come through here: the listener
    /// asked for that voice.
    func importedCommentaryPrompts(includeAnnounced: Bool) -> [ImportedCommentaryPrompt] {
        guard SharedMarginPrompts.playsOnLoadedSession(openItemId: selectedItem.id, loadedItemId: snapshot.itemId) else { return [] }
        return SharedMarginPrompts.prompts(
            layers: selectedItem.importedCommentaryLayers,
            recordsByLayerID: selectedItem.importedCommentaryInterjections,
            announcedIDs: includeAnnounced ? [] : sharedMarginOffers.announcedIDs, // nextOffer's autoclosure runs inside its modify of sharedMarginOffers
            includeAnnounced: includeAnnounced, durationMs: selectedItem.mediaDurationMs
        )
    }

    func jumpToImportedCommentary(interjectionID: String) -> Bool {
        guard let prompt = importedCommentaryPrompts(includeAnnounced: true)
            .first(where: { $0.interjection.id == interjectionID }) else {
            reportFailure("The selected Shared Margin is no longer available.")
            return false
        }
        let sourceWasPlaying = snapshot.status.isPlaybackActive
        let offersBefore = sharedMarginOffers // a refused seek gives the Margin back to the crossing (audit on b533097)
        sharedMarginOffers.markAnnounced(prompt.id)
        if sourceWasPlaying { pause() }
        // A Margin still waiting for its placement pass is at the sender's time (#3059), as it is when the episode reaches it.
        // A seek that failed (a prepared narration refuses a passage past its render, audit on 476eeb7) has reported why;
        // the friend's voice must not then play at wherever the source was, so the jump stops and the source goes on.
        // It was never heard, so it stays unannounced: the source offers it when it does reach that place.
        func failed() -> Bool {
            sharedMarginOffers.undoAnnouncement(prompt.id, restoringFrom: offersBefore)
            return jumpFailed(sourceWasPlaying: sourceWasPlaying)
        }
        if let mediaTimeMs = prompt.mediaTimeMs {
            guard seekMedia(toMediaTimeMs: mediaTimeMs) else { return failed() }
        } else if let charOffset = prompt.interjection.resolution.localStartChar {
            guard seekText(toCharOffset: charOffset) else { return failed() }
        } else if prompt.plan == .afterOthers {
            // No usable time in this copy (#3789): a tap plays the Margin where the listener is, never at a made-up place.
        } else {
            reportFailure("The selected Shared Margin does not have a verified local position.")
            return failed() // the same: never heard, and the source it paused goes on
        }
        // Only a listener's go-to lands here (#5689), and only one that found its Margin turns Margins on.
        endQuietListenOnExplicitStart(itemId: selectedItem.id)
        presentImportedCommentaryPrompt(prompt, sourceWasPlaying: sourceWasPlaying, arrival: .jumpedTo)
        screen = .playback
        diagnostics["lastSharedMarginNavigation"] = "opened:\(interjectionID)"
        return true
    }

    /// The jump's seek failed and reported why: the source the jump paused plays on from where it was, and no card shows.
    private func jumpFailed(sourceWasPlaying: Bool) -> Bool {
        if sourceWasPlaying, !snapshot.status.isPlaybackActive { resumePlayback(returningFromMargin: true) } // the item keeps its mode (#4677)
        return false
    }

    /// Only one Margin voice sounds at a time (#1671). A moment's voice is the conductor's own player, apart from
    /// `marginVoicePlayer`, so starting a Margin through the other route has to stop it. True when the voice was
    /// sounding, so the source it held paused is the Margin's to bring back; a voice the listener had paused leaves
    /// everything paused, as before (#1538). The stop is logged by `endMarginMoment`.
    @discardableResult
    func endMarginMomentVoiceIfPlaying() -> Bool {
        guard let conductor = marginMomentConductor, conductor.isPlayingVoice else { return false }
        let wasSounding = !conductor.isVoicePaused
        endMarginMoment()
        return wasSounding
    }

    /// A moment's voice is about to start (the conductor calls this before each voice): a Margin voice from the other
    /// player stops first, then the audio session is set for speech (#1671).
    func prepareMarginMomentVoice() throws {
        if playingImportedCommentary != nil || playingInterjectionAudioId != nil { stopInterjectionAudioPlayback() }
        if !momentVoiceIsOpenInLog { recordMarginVoiceEvent("start", player: "moment") } // not on a resume
        #if os(iOS)
        try PlaybackAudioSessionPolicy.ensurePlaybackCategory(options: [.duckOthers])
        try AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    /// The moment's voice is over (it ended, was skipped, failed to load or was cut): log its stop once. Called from
    /// every route that ends it, so the log shows which players overlapped (#1671).
    func recordMarginMomentVoiceEnded() {
        if momentVoiceIsOpenInLog { recordMarginVoiceEvent("stop", player: "moment") }
    }

    /// The Margin moment is being ended (`endMarginMoment`): its voice's stop is logged, and a hear-it-land playback that
    /// never reported its end is forgotten, so it can't leave its card line behind (#4713).
    func recordMarginMomentEnded() {
        recordMarginMomentVoiceEnded()
        hearItLandPlaybackCancelled()
    }

    /// The log's last moment entry is a start with no stop after it.
    private var momentVoiceIsOpenInLog: Bool {
        let events = diagnostics["marginVoice.events"]?.components(separatedBy: " | ") ?? []
        return events.last { $0.hasSuffix(":moment") } == "start:moment"
    }

    /// Diagnostics keep the last ten Margin voice starts and stops with the player that made them (own, shared or
    /// moment), oldest first, so a report of two voices at once names the two players (#1671).
    func recordMarginVoiceEvent(_ event: String, player: String) {
        let events = (diagnostics["marginVoice.events"]?.components(separatedBy: " | ") ?? []) + ["\(event):\(player)"]
        runtimeDiagnostics.keep("marginVoice.events", events.suffix(10).joined(separator: " | "))
    }

    /// Jumps to a Margin's place in its own session, then plays the source at the speed the listener has set. The
    /// session comes back at the rate it last played at (a text item's 1.5×, say) while the screen shows the global
    /// media rate, so without this the source and the Margin's voice played faster than the 1× shown (#1670).
    func playAnchorAtShownRate(_ interjection: Interjection, engine: SessionEngine) throws -> SessionSnapshot {
        try applyPreferredPlaybackRate(to: try engine.playInterjectionAnchor(interjection), engine: engine)
    }

    /// The speed a Margin voice plays at, next to the source's and the one shown, so Diagnostics can say whether what
    /// was heard matched the screen (#1670). `source` is what the session asked for; `player` is read back from the
    /// podcast player itself (n/a when the client can't tell), and `voicePlayer` from the Margin voice's own player.
    @discardableResult
    func recordMarginVoiceRate(_ kind: String) -> Double {
        let voice = Self.marginPlaybackRate(itemPlaybackRate: snapshot.playbackRate)
        func text(_ rate: Double?) -> String { rate.map { String(format: "%.2f", $0) } ?? "n/a" }
        let sourcePlayer = (sessionAudioPlaybackClient ?? audioPlaybackClientOverride)?.currentPlayerRate()
        let voicePlayer = marginVoicePlayer.currentPlayer.map { Double($0.rate) }
        diagnostics["marginVoice.rate"] = String(
            format: "%@;voice=%.2f;source=%.2f;shown=%.2f;player=%@;voicePlayer=%@", kind, voice, snapshot.playbackRate,
            isMediaPlaybackSnapshot ? mediaPlaybackRate : speechPlaybackRateMultiplier, text(sourcePlayer), text(voicePlayer))
        return voice
    }

    nonisolated static func marginPlaybackRate(itemPlaybackRate: Double) -> Double {
        guard itemPlaybackRate.isFinite else { return 1 }
        return max(0.25, min(3, itemPlaybackRate))
    }

    private func playImportedCommentaryCue() {
        #if canImport(AVFoundation)
        do { try marginVoicePlayer.playCue() } catch {
            diagnostics["importedCommentaryCue"] = "failed:\(SafeErrorText.describe(error))"
        }
        #endif
    }
}

extension Gate1AppModel: MarginVoicePlayerHost {
    var marginVoiceMixesWithOtherAudio: Bool { mixesWithOtherAudio }

    /// Your Margin played to its end. When playing it paused the source, the source plays again, and on a podcast the
    /// item's later spoken Margins follow as playback reaches them (owner's call on #1538). A stop the listener asks
    /// for, a recording or a failure never gets here, so none of them resumes anything.
    func marginVoiceOwnPlaybackEnded() {
        let playedID = playingInterjectionAudioId, playedSessionID = playingInterjectionAudioSessionID
        let recordedOver = marginVoicePlayer.ownRecordedOverMarginIdentities
        let returnsSource = sharedMarginReturn.returnsSourceWhenVoiceEnds(resumeSource: true)
        noteMarginHeard(MarginHearing(isListenersOwn: true, kind: .spoken, outcome: .reachedEnd))
        stopInterjectionAudioPlayback()
        guard returnsSource, snapshot.status == .paused else { return }
        resumePlayback(returningFromMargin: true)
        if let playedID, let playedSessionID {
            continueWithLaterMargins(afterOwnMarginID: playedID, sessionID: playedSessionID, skipping: recordedOver)
        }
    }

    /// A podcast has no later Margins to wait for unless the listener recorded some. An article just resumes.
    private func continueWithLaterMargins(afterOwnMarginID id: String, sessionID: String, skipping recordedOver: Set<String>) {
        guard let store, let itemID = snapshot.itemId, let position = snapshot.currentMediaTimeMs,
              let saved = (try? store.loadInterjections(sessionId: sessionID))?.first(where: { $0.id == id }),
              saved.itemId == itemID, allowsAutomaticMargin(itemId: itemID) else { return } // nothing follows while off (#5689)
        // Compared with `position`, so on the clock of the file playing: a note's Shorter pauses version runs on its own (#4779).
        let onClock = SpokenNoteCleanClock.onPlayingClock([saved] + inlineSpokenMargins(itemId: itemID, store: store), mediaURL: openSessionMediaURL)
        let played = onClock[0], spoken = Array(onClock.dropFirst())
        guard played.isInlineSpokenMargin, played.hasPlace, let playedMs = played.anchor.mediaTimeMs else { return }
        let playedIdentity = Self.marginIdentity(played)
        // The Margin just recorded over this one (#1672) sits at its place; the listener just made it, so it doesn't play next.
        // Only Margins with a place and a time can follow (#4233): a missing time is never read as 0:00.
        let anchors = spoken.compactMap { margin -> MarginMomentAnchor? in
            guard margin.hasPlace, let ms = margin.anchor.mediaTimeMs else { return nil }
            return MarginMomentAnchor(marginId: Self.marginIdentity(margin), mediaTimeMs: ms)
        }
            .filter { !recordedOver.contains($0.marginId) }
        guard anchors.contains(where: { $0.marginId != playedIdentity && $0.mediaTimeMs > position }) else { return }
        var voiceURLs: [String: URL] = [:]
        for margin in spoken {
            if let path = margin.audioPath { voiceURLs[Self.marginIdentity(margin)] = resolvedInterjectionAudioURL(for: path) }
        }
        endMarginMoment()
        startMarginMoment(
            sequence: MarginMomentSequence(
                itemId: itemID,
                resumingAtMediaTimeMs: position,
                playedMargin: MarginMomentAnchor(marginId: playedIdentity, mediaTimeMs: playedMs),
                otherMargins: anchors
            ),
            voiceURLs: voiceURLs,
            title: "Your Margin",
            isApproximate: false,
            listening: true
        )
    }

    func marginVoiceOwnPlaybackFailed() {
        stopInterjectionAudioPlayback()
        reportFailure("This Margin's audio couldn't be played.")
    }

    func marginVoiceSharedMarginHeard(_ margin: ImportedCommentaryInterjection) {
        markSharedMarginHeard(margin)
    }

    func marginVoiceSharedPlaybackEnded() {
        noteHeldVoiceLine("sharedVoice.endedAt", "\(marginVoicePlayer.sharedClockLine) \(SharedCardClock.now)") // #6777
        stopImportedCommentaryPlayback(resumeSource: true)
        offerNextMarginWaitingForTheEnd()
    }

    func marginVoiceRemoteCommand(_ command: CompactControlCommand) {
        dispatchGate2CompactCommand(command, origin: "imported_margin_remote")
    }
}

/// "Play this moment" for your own spoken Margins, moved out of `Gate1AppModel.swift` (hot-file ratchet, #1538), now with its clock (#1577).
extension Gate1AppModel {
    /// Spoken Margins get the full moment: lead-in, the Margin inline, then the item's other spoken Margins as
    /// playback reaches them. Written Margins keep playing from the anchor. A Margin anchored only by text position
    /// (an article read aloud on the device, #1577) counts its lead-in in narration time; see `MarginMomentClock`.
    func startMarginMomentIfSpoken(_ interjection: Interjection, store: SQLiteSessionStore) {
        guard interjection.isSpokenItemMargin else { return }
        let clock = reviewSourceClock // the one Margin clock choice (#6775)
        // The moment seeks the source and waits for it on the clock of the file playing: a note's Shorter pauses version
        // runs on its own, while Margins are saved on the recording's (#4779).
        // On a text written over before #5523 the lead-in and the later Margins use their passages' new places, and a
        // Margin whose passage is gone is not waited for (the engine refused to open one).
        let drafts = selectedItem.id == interjection.itemId ? selectedItem.drafts : DraftDetail()
        guard drafts.placement(of: interjection.id) != .missing else { return }
        let onClock = SpokenNoteCleanClock.onPlayingClock(
            drafts.placedForPositions([interjection] + spokenItemMargins(itemId: interjection.itemId, store: store)),
            mediaURL: openSessionMediaURL)
        let played = onClock[0], spoken = Array(onClock.dropFirst())
        let text = clock.isNarratedText ? narratedMomentText(itemId: interjection.itemId) : ""
        guard let anchors = MarginMomentPlanner.anchors(
            played: played, among: spoken, clock: clock, targetMediaTimeMs: snapshot.currentMediaTimeMs, text: text
        ) else { return }
        var voiceURLs: [String: URL] = [:]
        for margin in spoken + [interjection] {
            if let path = margin.audioPath { voiceURLs[Self.marginIdentity(margin)] = resolvedInterjectionAudioURL(for: path) }
        }
        startMarginMoment(
            sequence: MarginMomentSequence(
                itemId: interjection.itemId,
                target: anchors.target,
                otherMargins: anchors.others,
                tickAdvanceLimitMs: clock.tickAdvanceLimitMs
            ),
            voiceURLs: voiceURLs,
            title: "Your Margin",
            isApproximate: false,
            clock: clock
        )
    }

    /// "Play it now" on the coming-up cue, and Next Margin inside your own Margin's lead-in (moved here, hot-file ratchet).
    func playMarginMomentNow() {
        sleepTimerFade.sourceHold.note(.listener(.startedMargin)) // (#6391)
        marginMomentConductor?.playTargetNow()
    }

    /// Stops the Margin that's playing and continues the item.
    func skipMarginMomentVoice() {
        sleepTimerFade.sourceHold.note(.listener(.leftVoice)) // (#6391)
        marginMomentConductor?.skipVoice()
    }

    /// Pause or play on a Margin moment's or review's voice. Every resume of a paused voice is the listener's (Play in
    /// the app, the Lock Screen, headphones), so it ends a sleep timer's hold, as the shared and own voices' setters
    /// and the Skim summary's do (#6391). Call this rather than the conductor's `setVoicePaused(false)`.
    func setMarginMomentVoicePaused(_ paused: Bool) {
        if !paused { sleepTimerFade.sourceHold.note(.listener(.resumedVoice)) }
        marginMomentConductor?.setVoicePaused(paused)
    }

    /// The text a narrated Margin moment plans its lead-in on. The item's detail on screen already holds it, and both
    /// callers set `selectedItem` to this item first, so it is not read from the store on the main actor again (#2506).
    /// Another item's detail gives no text, which only loses the sentence-start snap, and is noted in Diagnostics.
    private func narratedMomentText(itemId: String) -> String {
        guard let text = selectedItem.text(forItem: itemId) else {
            diagnostics["marginMoment.textUnavailable"] = itemId
            return ""
        }
        return text
    }

    /// The listener's spoken Margins on the item, from every session, in no particular order.
    func inlineSpokenMargins(itemId: String, store: SQLiteSessionStore) -> [Interjection] {
        spokenItemMargins(itemId: itemId, store: store).filter(\.isInlineSpokenMargin)
    }

    /// The same, including those anchored only by a text position.
    func spokenItemMargins(itemId: String, store: SQLiteSessionStore) -> [Interjection] {
        let sessions: [Session] = (try? store.loadSessions(itemId: itemId)) ?? []
        return sessions
            .flatMap { session -> [Interjection] in (try? store.loadInterjections(sessionId: session.id)) ?? [] }
            .filter(\.isSpokenItemMargin)
    }

    /// Where the source stands on the moment's own clock: its media time, or the narration time of the text
    /// being read. The coming-up card counts down on this.
    var marginMomentPositionMs: Int? { marginMomentPositionMs(in: snapshot) }

    func marginMomentPositionMs(in current: SessionSnapshot) -> Int? {
        guard marginMomentClock.isNarratedText else { return current.currentMediaTimeMs }
        return current.currentTextStart.map(marginMomentClock.position(forTextOffset:))
    }

    /// The conductor's seek (to the Margin on "Play it now", or back to the start of the lead-in).
    func seekMarginMomentSource(toPosition position: Int) {
        marginCapture.forgetSharedReply() // every conductor jump ends the reply window (#5238)
        if marginMomentClock.isNarratedText {
            seekText(toCharOffset: marginMomentClock.textOffset(forPosition: position), byListener: false)
        } else {
            seekMedia(toMediaTimeMs: position, byListener: false)
        }
    }

    /// Starts the moment's lead-in: the source seeks back to the lead-in's start. An article read aloud goes back
    /// to the start of the sentence nearest thirty seconds before the Margin, so speech doesn't begin mid-sentence.
    func startMarginMomentLeadIn(_ conductor: MarginMomentConductor, target: MarginMomentAnchor, itemId: String, resuming: Bool) {
        let clock = marginMomentClock
        if resuming {
            conductor.startListening(atMediaTimeMs: snapshot.currentMediaTimeMs)
        } else if clock.isNarratedText {
            let text = narratedMomentText(itemId: itemId)
            // From the run-up the sequence decided: a moment's, or a review's shorter one (#5409).
            let start = clock.leadInStartOffset(
                fromPosition: conductor.sequence.startMediaTimeMs, toTargetPosition: target.mediaTimeMs, in: text)
            seekText(toCharOffset: start)
            conductor.startListening(atMediaTimeMs: clock.position(forTextOffset: start))
        } else {
            conductor.start()
        }
    }
}

// Moved out of Gate1AppModel.swift unchanged (#3961), to make room for the one counter that change adds there.
extension Gate1AppModel {
    /// One `margin.tap` line for a tap on a Margin's play button, so a tap that did nothing leaves a trace (#4447).
    func recordMarginTap(_ origin: MarginTapOrigin, _ outcome: MarginTapOutcome) {
        recordDeveloperDiagnostic("margin.tap", outcome.diagnosticFields(origin: origin))
    }

    /// Tapping a shared Margin in the Timeline plays its moment (#158): a lead-in, their voice, then the item.
    /// Position is the best the app has: a verified or interpolated match, else the sender's own time.
    /// Returns nothing, as on `main`: callers use it in `? :` beside `Void` calls (`PlaybackNowView`), where a `Bool` won't compile.
    func playSharedMarginMoment(_ row: SharedMarginRow) {
        _ = playSharedMarginMomentReachedSource(row)
    }

    /// `playSharedMarginMoment`, for Skim: true when the source is at the Margin, its moment started or the passage route
    /// got there (Skim seeks to the stop otherwise).
    func playSharedMarginMomentReachedSource(_ row: SharedMarginRow) -> Bool {
        endQuietListenOnExplicitStart(itemId: row.layer.itemId) // a Margin the listener started turns Margins on (#5689)
        noteCatchUp(.play) // playing a Margin puts the caught-up card away (#4785)
        // A Margin matched at a passage of the listener's text goes there, not to the sender's time (#6425).
        let route = SharedMarginListPlay.route(
            row.interjection, in: row.layer, sessionItemId: hasActiveSession ? snapshot.itemId : nil, selectedItemId: selectedItem.id)
        // On a partly rendered narration a Margin matched past the render has no time there yet: it goes to its passage,
        // read on with on-device speech, rather than failing an enabled button (audit on 0253d69, finding 1).
        let passageOnNarration = row.layer.itemId.map { itemId in
            selectedItem.id == itemId && SharedMarginMomentPlace.goesToPassage(
                row.interjection, in: row.layer, sessionClock: engine?.sharedMarginClock(itemId: itemId))
        } ?? false
        guard route == .textPassage || passageOnNarration else {
            let outcome = startSharedMarginMoment(row)
            recordMarginTap(.shared, outcome)
            if marginMoment != nil { hearStopAfterGoingToIt(row) } // an "About here" podcast stop is listened for (#6505)
            return marginMoment != nil // what Skim asked before #6425
        }
        let outcome = startSharedMarginAtPassage(row)
        recordMarginTap(.shared, outcome)
        if case .refused = outcome { return false }
        return true // the source is at the passage, whether the voice started or waits for its reading
    }

    private func startSharedMarginMoment(_ row: SharedMarginRow) -> MarginTapOutcome {
        guard !rejectNavigationOrSessionMutationWhileRecording("play_shared_margin_moment") else { return .refused(.recordingInProgress) }
        guard let itemID = row.layer.itemId else {
            reportFailure("The source for this shared Margin isn't in your Library.")
            return .refused(.sourceNotInLibrary)
        }
        // On the listener's narration a text-matched Margin plays where its Skim stop and its row put it (#6459).
        guard let position = SharedMarginMomentPlace.position(
            row.interjection, sessionClock: engine?.sharedMarginClock(itemId: itemID)) else {
            reportFailure("This shared Margin has no position in the episode.")
            return .refused(.noPosition)
        }
        let audio = WrittenMarginReadings.audio(for: row.interjection, in: row.layer, voiceFile: resolvedApplicationSupportAssetURL(for:)) // a recording or a written Margin's reading, as every way to play one asks (#3412)
        if WrittenMarginReadings.waitsThenPlays(audio, row: row, model: self) { return .waiting(.readingNotReady) } // the chosen voice's reading isn't made yet
        guard let voiceURL = WrittenMarginReadings.startingRender(audio) else {
            reportFailure(SharedMarginAudio.unavailableWords(for: row.interjection))
            return .refused(.noAudio)
        }
        endMarginMoment(); stopInterjectionAudioPlayback() // one Margin voice at a time: a paused one of yours mustn't take the resume below (#1672)
        if snapshot.itemId != itemID || !hasActiveSession,
           startItemOrHoldForTerms(id: itemID, thenAtPlace: { model, _ in _ = model.startSharedMarginMoment(row) }).heldForTerms {
            return .waiting(.termsUnanswered) // the Terms sheet keeps the tap (#6762)
        }
        guard snapshot.itemId == itemID else { return .refused(.itemDidNotOpen) } // startItem reported why
        // The moment plays this voice; the automatic shared-Margin prompt mustn't play it again.
        sharedMarginOffers.markAnnounced(row.interjection.id)
        let targetID = "shared::\(row.layer.id)::\(row.interjection.id)"
        startMarginMoment(
            sequence: MarginMomentSequence(itemId: itemID, target: MarginMomentAnchor(marginId: targetID, mediaTimeMs: position.mediaTimeMs, label: row.collectionLabel, leadInMs: row.interjection.senderLeadInMs), otherMargins: []),
            voiceURLs: [targetID: voiceURL],
            title: "\(row.collectionLabel)'s Margin",
            isApproximate: position.isApproximate
        )
        let earlier = marginMomentConductor?.onVoiceStarted // the reply window's hook (#5238)
        marginMomentConductor?.onVoiceStarted = { earlier?($0) }
        // Heard after 5 s of the voice, or all of a shorter one, not at its first sound (#5701).
        let earlierHeard = marginMomentConductor?.onVoiceHeard
        marginMomentConductor?.onVoiceHeard = { [weak self] in earlierHeard?($0); if $0 == targetID { self?.markSharedMarginHeard(row.interjection) } }
        // Their voice gets the same chime as the automatic prompt, unless the layer is muted (#932).
        marginMomentConductor?.chimedMarginIds = row.layer.isMuted ? [] : [targetID]
        marginMomentConductor?.onChimeStarted = { [weak self] in self?.diagnostics["marginMoment.chime"] = "played:\($0)" }
        WrittenMarginReadings.rewordUnavailable(on: marginMomentConductor, marginId: targetID, audio: audio, model: self) // a reading that isn't there at its turn
        if !snapshot.status.isPlaybackActive { resumePlayback() }
        screen = .playback
        return .started
    }
}
