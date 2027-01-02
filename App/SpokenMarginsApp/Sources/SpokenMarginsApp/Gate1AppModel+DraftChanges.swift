import Foundation
import SwiftUI
import SessionKit

/// A "Hear what changed" run and the plan it plays from (#6006). The plan carries the asking Margins the card shows.
struct ActiveDraftChanges: Equatable {
    var run: DraftChangesRun
    let plan: DraftChangesPlan
}

/// "Hear what changed" (#6006): a later draft's changed passages only, each after the spoken Margin on the earlier draft
/// that asked for it. The rules are SessionKit's (`DraftChanges`, `DraftChangesRun`); this file starts the draft, seeks
/// between changes on the progress tick and hands the Now card its words. It reads nothing from the store: the plan was
/// built with the item screen's detail, off the main thread.
///
/// It adds no playback state machine: the draft plays as ever, and the run only seeks at a change's end. Any move the
/// listener makes outside a change, Play on, another item or a Margin moment ends it and the draft plays on.
extension Gate1AppModel {
    /// The drafts a run can play: read aloud on the device, where the playhead is a character offset in the draft's text.
    /// A draft whose narration was prepared plays on media time, which no change's place is counted in.
    func draftChangesCanPlay(itemId: String) -> Bool {
        selectedItem.id == itemId && !selectedItem.startsOnMedia
    }

    /// Starts the draft and goes to its first change.
    func hearDraftChanges(itemId: String, plan: DraftChangesPlan) {
        guard var run = DraftChangesRun(itemId: itemId, changes: plan.changes) else {
            startItem(id: itemId)
            return
        }
        if snapshot.itemId != itemId || !snapshot.status.isPlaybackActive,
           startItemOrHoldForTerms(id: itemId, thenAtPlace: { model, _ in model.hearDraftChanges(itemId: itemId, plan: plan) }).heldForTerms {
            return // the Terms sheet keeps the tap (#6762)
        }
        guard snapshot.itemId == itemId, isTextReadingSnapshot else {
            // Offline, the Terms unanswered, a recording, or a draft on media time: nothing to hop on. What did start plays.
            diagnostics["draftChanges"] = "not_started"
            return
        }
        let step = run.start()
        draftChanges = ActiveDraftChanges(run: run, plan: plan)
        diagnostics["draftChanges"] = "started:changes=\(run.changes.count)"
        showNowRequests += 1
        apply(step)
    }

    /// The progress tick's look at the run: called with every new snapshot while the source plays.
    func observeDraftChanges(_ current: SessionSnapshot) {
        guard var active = draftChanges else { return }
        // Another target on the same item (a spoken turn after a Margin) counts in its own text: wait for the draft.
        if current.itemId == active.run.itemId, current.targetType != TargetType.itemTextTTS.rawValue { return }
        guard current.itemId == active.run.itemId, let offset = current.currentTextStart else {
            endDraftChanges("other_item")
            return
        }
        // The draft ended under the last change (its end is the draft's end): finished, already paused.
        if !current.status.isPlaybackActive, !current.stoppedByWaitOrFailure,
           current.currentPlaybackProgressPercent >= ItemFinishedRule.atEndPercent {
            if active.run.sourceEnded() {
                draftChanges = active
                AccessibilityNotification.Announcement(active.run.announcement).post()
                diagnostics["draftChanges"] = "finished_at_end"
            } else if !active.run.isFinished {
                endDraftChanges("source_ended")
            }
            return
        }
        if active.run.isFinished {
            // The end card stays while the draft is paused; playing on from it puts it away.
            endDraftChanges("played_on_after_end")
            return
        }
        let step = active.run.observe(offset: offset)
        if active != draftChanges { draftChanges = active }
        apply(step)
    }

    /// "Next change" on the card: cuts the asking Margin's voice and goes on, or ends with the end card after the last.
    func nextDraftChange() {
        guard var active = draftChanges else { return }
        cutDraftChangesVoice()
        let step = active.run.next()
        draftChanges = active
        if case .goTo = step, !snapshot.status.isPlaybackActive { resumePlayback() }
        apply(step)
    }

    /// "Play on": the run ends and the draft plays on from where it is.
    func playOnFromDraftChanges() {
        cutDraftChangesVoice() // the asking Margin stops; the draft plays on under nothing
        endDraftChanges("play_on")
        if !snapshot.status.isPlaybackActive { resumePlayback() }
    }

    /// "Play the whole draft" on the end card: from the start of the draft.
    func playWholeDraftAfterChanges() {
        endDraftChanges("whole_draft")
        seekText(toCharOffset: 0)
        if !snapshot.status.isPlaybackActive { resumePlayback() }
    }

    /// Lets the run go. A Margin moment starting, another item or the listener's own move all end it here.
    func endDraftChanges(_ reason: String) {
        guard draftChanges != nil else { return }
        draftChanges = nil
        diagnostics["draftChanges"] = "ended:\(reason)"
    }

    private func apply(_ step: DraftChangesRun.Step) {
        switch step {
        case .keepPlaying:
            break
        case .goTo(let index, let offset):
            guard let active = draftChanges else { return }
            seekText(toCharOffset: offset)
            AccessibilityNotification.Announcement(active.run.announcement).post()
            // The spoken Margin that asked for this change plays first, then the passage (`toggleInterjectionAudioPlayback`
            // pauses the draft and gives it back when the voice ends). A written one shows on the card; one whose audio is
            // gone plays nothing extra.
            if let asking = active.run.changes[index].askingMarginIds.lazy.compactMap({ active.plan.askingMargins[$0] }).first,
               asking.isSpoken, let url = asking.margin.audioPath.flatMap(resolvedInterjectionAudioURL(for:)),
               FileManager.default.fileExists(atPath: url.path) {
                toggleInterjectionAudioPlayback(asking.margin)
            }
        case .finish:
            if snapshot.status.isPlaybackActive { pause() }
            if let active = draftChanges { AccessibilityNotification.Announcement(active.run.announcement).post() }
            diagnostics["draftChanges"] = "finished"
        case .leave:
            endDraftChanges("moved")
            reportConfirmation("Playing the whole draft from here.")
        }
    }

    /// Stops an asking Margin's voice the run started, without giving the draft back: the run seeks and plays on itself.
    private func cutDraftChangesVoice() {
        guard let id = playingInterjectionAudioId, let active = draftChanges,
              active.plan.askingMargins[id] != nil else { return }
        stopInterjectionAudioPlayback()
    }
}
