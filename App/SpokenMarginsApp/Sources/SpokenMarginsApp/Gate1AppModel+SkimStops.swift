import Foundation
import SessionKit

/// Skim goes to the next chapter or Margin, whichever comes first (#460). The ordering is `SkimStops` and the choice
/// between a stop and the scene summary is `SkimStopRouting`, both in SessionKit. This reads the playing item's
/// chapters and Margins into them and carries out the press, through the playback paths that already exist: the
/// chapter jumps, and the Margin moment ("Play this moment", #159) for a Margin, whose lead-in a second press skips.
/// It keeps no state of its own: the running Margin moment is the only memory a second press needs. It sits in its own
/// file so `Gate1AppModel` does not grow.
extension Gate1AppModel {
    /// The playing item's stops, or nil when Skim has no source (a recording, no store, not a media or text item).
    var skimStopList: SkimStops? {
        guard let source = skimSource, let page = skimPage(source.itemId) else { return nil }
        // A share or reply sheet for another item holds it in `selectedItem`; a press must not swap that out from under the
        // sheet, or the packet could name the wrong source (#5050).
        guard selectedItem.id == source.itemId || !isSharingInterjectionsPresented else { return nil }
        let itemId = source.itemId
        let usesText = source.usesTextPositions
        let unit: SkimStops.PositionUnit = usesText
            ? .characters(perSecond: ListeningTimeEstimator.defaultCharactersPerSecond) : .milliseconds
        // A set of stops the listener's AI or a friend marked (#5475): silent stops, kept even with Margins off (they never
        // interrupt), and while it has placed stops Skim goes stop to stop instead of chapter to chapter.
        // An end mark (#6468) is where the useful part ends, never a place to go to: Skim passes over it.
        let stopLayerStops = sharedMarginRows.filter {
            $0.layer.itemId == itemId && $0.layer.isStopLayer && !$0.interjection.isEndStop
                && SharedMarginListPlay.isSilentSkimStop($0.interjection, in: $0.layer)
        }.map(\.interjection)
        let prefersStops = !stopLayerStops.isEmpty
        // The playing source's clock: on an article's narration a friend's text Margin is a stop at its passage there (#6459).
        let sharedClock = engine?.sharedMarginClock(itemId: itemId)
        // Margins off for this listen (#5689): Skim keeps its chapters and scenes and leaves every Margin stop out.
        guard allowsAutomaticMargin(itemId: itemId) else {
            return SkimStopRouting.stops(
                textChapters: page.chapters,
                mediaChapters: mediaChaptersOrScenes(of: page),
                ownMargins: [], sharedMargins: [], silentSharedMargins: stopLayerStops, silentOwnMargins: [], unit: unit,
                sharedClock: sharedClock, prefersMarginStops: prefersStops)
        }
        // A written-over text's missing passages are no stop; a moved one's stop is at its new place (#5523).
        let own = page.drafts.placedForPositions(
            marginRows.map(\.interjection).filter { $0.itemId == itemId && $0.isSpokenItemMargin })
        var layerIsEligible: [String: Bool] = [:] // once per layer, not once per Margin
        // A friend's Margin that is never read aloud is a stop too: Skim goes to its place and plays on, with nothing spoken (#4934).
        let silent = sharedMarginRows.filter {
            $0.layer.itemId == itemId && !($0.layer.isStopLayer && $0.interjection.isEndStop)
                && SharedMarginListPlay.isSilentSkimStop($0.interjection, in: $0.layer)
        }.map(\.interjection)
        let shared = sharedMarginRows.filter { row in
            guard row.layer.itemId == itemId, SharedMarginAudio.canOffer(row.interjection) else { return false }
            if let known = layerIsEligible[row.layer.id] { return known }
            let eligible = Self.isImportedCommentaryLayerPlaybackEligible(
                row.layer, records: page.importedCommentaryInterjections[row.layer.id] ?? [])
            layerIsEligible[row.layer.id] = eligible
            return eligible
        }.map(\.interjection)
        return SkimStopRouting.stops(
            textChapters: page.chapters,
            mediaChapters: mediaChaptersOrScenes(of: page),
            ownMargins: own, sharedMargins: shared, silentSharedMargins: silent,
            // The listener's own written Margins are silent stops too: a Mark, a Siri note, a live-session note (#4938).
            silentOwnMargins: ownWrittenSkimMargins(itemId: itemId), unit: unit, sharedClock: sharedClock,
            prefersMarginStops: prefersStops)
    }

    /// The open item's own written Margins that are Skim stops (`SilentMarginWords.ownWrittenGoesTo`, #4938).
    func ownWrittenSkimMargins(itemId: String) -> [Interjection] {
        (skimPage(itemId)?.drafts ?? DraftDetail()).placedForPositions(
            marginRows.map(\.interjection).filter { $0.itemId == itemId && SilentMarginWords.ownWrittenGoesTo($0) })
    }

    func skimStopChoice(direction: SkimDirection, at position: Int, summaryDestination: Int?) -> SkimStopRouting.Choice {
        let target: SkimStops.Target?
        if let stops = skimStopList {
            // Never the silent stop the listener was just taken to, whichever way the seek landed (`SilentMarginLanding.skimTarget`).
            // A pure read, so the arrows may ask it while a view builds.
            if let landing = silentMarginLanding, landing.itemId == skimSource?.itemId {
                target = landing.skimTarget(direction: direction, playhead: position, in: stops, leadInMs: MarginMomentSequence.defaultLeadInMs)
            } else {
                target = direction == .forward
                    ? stops.next(playhead: position, leadInMs: MarginMomentSequence.defaultLeadInMs)
                    : stops.previous(playhead: position, leadInMs: MarginMomentSequence.defaultLeadInMs)
            }
        } else {
            target = nil
        }
        return SkimStopRouting.choose(direction: direction, stop: target, summaryDestination: summaryDestination)
    }

    func skimMomentPress(direction: SkimDirection) -> SkimStopRouting.MomentPress {
        SkimStopRouting.press(direction: direction, moment: SkimStopRouting.MomentState(marginMoment, positionMs: marginMomentPositionMs))
    }

    func skimRunMomentPress(_ press: SkimStopRouting.MomentPress) {
        if press != .navigate { silentMarginLanding = nil } // a press that acts ends the card for a silent Margin the listener went to (#4934)
        switch press {
        case .navigate: break
        case .playMarginNow: playMarginMomentNow()
        case .skipVoice: skipMarginMomentVoice()
        case .endMomentThenNavigate:
            // A voice that was sounding had paused the source: bringing it back is the moment's to do (#1538).
            if endMarginMomentVoiceIfPlaying() { resumePlayback(returningFromMargin: true) } else { endMarginMoment() }
        }
    }

    func skimGo(to target: SkimStops.Target) {
        guard let itemId = skimSource?.itemId else { return }
        // The jumps and Margin playback below act on the open page: from another item's page, the press first goes back to
        // the loaded item's player, so it never starts the other item (#7093).
        if selectedItem.id != itemId { openPlayback() }
        guard selectedItem.id == itemId else { return }
        // A press that lands on a stop ends the card for a silent Margin the listener went to (#4934). Only a press runs this, never
        // a view's read, so it may write. The next change reads `silentMarginLanding` in `skimStopChoice` first, so it clears after that.
        // The landing is kept for the voiced branch: a seek to a note can land a second short of it, and the press has passed every
        // note it gathered (#4938). Dismissed or not: `skimTarget` skips its notes either way; `startPlayhead` checks its window.
        let landed = silentMarginLanding.flatMap { $0.itemId == itemId ? $0 : nil }
        silentMarginLanding = nil
        // A friend's Margin that is sounding or waiting gives way: the stop is where the listener is going now.
        if playingImportedCommentary != nil { stopImportedCommentaryPlayback(resumeSource: false) }
        dismissPendingImportedCommentary()
        let stop = target.stop
        switch stop.kind {
        case .chapter: goToSkimChapter(id: stop.id)
        case .margin:
            // A silent Margin has nothing to start: it is a place, like a chapter. Checked before `startSkimMargin`, which would
            // report a failure for a Margin with no voice (#4934).
            if stop.isSilent { goToSilentSkimStop(stop, itemId: itemId); return }
            let playhead = SilentMarginLanding.startPlayhead(playhead: skimCurrentMediaTimeMs ?? 0, landing: landed, target: target)
            let started = startSkimMargin(id: stop.id, itemId: itemId)
            if started {
                // Already inside the lead-in window: never seek back (and replay the Margin before it); play it now.
                if SkimStopRouting.startAction(playhead: playhead, target: target) == .playNow { playMarginMomentNow() }
            } else {
                // The Margin could not start. Move to it anyway, so the next press goes on to the stop after it
                // instead of meeting this one again.
                if isTextReadingSnapshot { seekText(toCharOffset: stop.position) } else { seekMedia(toMediaTimeMs: stop.position) }
            }
        }
    }

    private func goToSkimChapter(id: String) {
        if let chapter = selectedItem.chapters.first(where: { $0.id == id }), isTextReadingSnapshot {
            jumpToChapter(chapter)
        } else if let chapter = playingMediaChapters.first(where: { $0.id == id }) {
            jumpToMediaChapter(chapter)
        } else if let scene = selectedItem.listeningMapScenes.first(where: { $0.id == id }) {
            jumpToListeningMapScene(scene)
        }
    }

    /// A Margin stop starts that Margin's moment: a lead-in, then the Margin inline, then the source carries on.
    /// False when nothing started.
    private func startSkimMargin(id: String, itemId: String) -> Bool {
        if let row = marginRows.first(where: { $0.interjection.id == id && $0.interjection.itemId == itemId }) {
            return playMarginMoment(row)
        }
        guard let row = sharedMarginRows.first(where: { $0.interjection.id == id && $0.layer.itemId == itemId }) else { return false }
        if isTextReadingSnapshot {
            // Text read aloud has no lead-in to seek to: a friend's Margin goes straight to it (#3220).
            guard let prompt = importedCommentaryPrompts(includeAnnounced: true).first(where: { $0.interjection.id == id }) else { return false }
            playSharedMarginNow(prompt)
            return true
        }
        // A passage start (#6425) runs no moment, so the answer is the tap's own, not `marginMoment`: read as "not started",
        // the press would seek back to the stop's position, the sender's time.
        return playSharedMarginMomentReachedSource(row) // reports its own failures
    }
}
