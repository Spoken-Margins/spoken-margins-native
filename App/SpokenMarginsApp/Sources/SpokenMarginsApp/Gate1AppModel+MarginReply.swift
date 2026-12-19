import Foundation
import SessionKit

/// Replying to a friend's shared Margin (#473): the Reply action starts the normal recorder, or the written
/// Margin screen, at the Margin's position in the listener's copy, and the saved Margin carries the link to its
/// parent. The link rides the capture request (see `MarginCaptureRequest.replyTo`), so every way of finishing
/// the recording keeps it.
extension Gate1AppModel {
    /// The shared Margin the recording on screen answers, for the recording screen to name.
    var pendingMarginReply: MarginReplyDraft? { marginCapture.pendingReply }

    /// The same, with the listener's switch to an independent Margin (#473).
    var pendingMarginReplyChoice: MarginReplyChoice { marginCapture.replyChoice }

    /// Reply to `row` by voice, or in writing. The source moves to the Margin's position first, so the reply is
    /// anchored to the moment it answers.
    func replyToSharedMargin(_ row: SharedMarginRow, inWriting: Bool) {
        replyToSharedMargin(row.interjection, in: row.layer, inWriting: inWriting)
    }

    /// The same for a Margin and its layer, as a playing friend's Margin holds them (#6157: Write while it plays).
    func replyToSharedMargin(_ margin: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer, inWriting: Bool) {
        guard !rejectNavigationOrSessionMutationWhileRecording("reply_to_shared_margin") else { return }
        // No reply to a stop (#5475): it came from no one's packet. An assistant's question is answered the same way (#6345).
        guard !layer.isStopLayer || margin.decision != nil, moveToReplyPlace(of: margin, in: layer) else { return }
        guard let reply = MarginReplyDraft(parent: margin, in: layer, siblings: decisionSiblings(layer)) else { return }
        if inWriting {
            beginWrittenMargin(answering: reply)
            return
        }
        marginCapture.setPendingReply(reply)
        beginInterjection()
        // The tap was refused (a save under way, Skim): nothing will clear the link, so it goes now.
        if !isRequestingRecordingPermission && !snapshot.isRecording { marginCapture.setPendingReply(nil) }
    }

    /// Opens `margin`'s item at its place on the player, so what the listener says or writes next is anchored to the
    /// moment it answers. False, with the reason reported, when it can't.
    func moveToReplyPlace(of margin: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer) -> Bool {
        guard let itemID = layer.itemId else {
            reportFailure("The source for this shared Margin isn't in your Library.")
            return false
        }
        guard let place = SharedMarginReplyPlace(margin) else {
            reportFailure("This shared Margin has no position in your copy, so a reply can't be placed.")
            return false
        }
        endMarginMoment()
        if playingImportedCommentary != nil { stopImportedCommentaryPlayback(resumeSource: false) }
        if snapshot.itemId != itemID || !hasActiveSession { startItem(id: itemID) }
        guard snapshot.itemId == itemID else { return false }
        switch place {
        case .media(let timeMs): guard seekMedia(toMediaTimeMs: timeMs) else { return false }
        case .text(let charOffset): guard seekText(toCharOffset: charOffset) else { return false }
        }
        screen = .playback
        return true
    }

    /// Every active Margin of `itemId` in thread order, for the lists and the Timeline.
    func marginThreadRows(itemId: String) -> [MarginThreadPresentation.Row] {
        MarginThreadPresentation.rows(
            itemId: itemId,
            localMargins: marginRows.map(\.interjection),
            layers: sharedMarginRows.map(\.layer),
            importedMargins: sharedMarginRows.map(\.interjection)
        )
    }

    /// The Margin a reply answers, when it is in this Library, with the place its own row shows (#5453).
    func marginParentContext(of reference: MarginReference, itemId: String) -> MarginThreadPresentation.ParentContext? {
        var localPlaces: [String: MarginPlaces.Place] = [:]
        for row in marginRows where row.interjection.itemId == itemId {
            if let place = row.place { localPlaces[row.interjection.sessionScopedId] = place }
        }
        return MarginThreadPresentation.parentContext(
            of: reference,
            itemId: itemId,
            localMargins: marginRows.map(\.interjection),
            layers: sharedMarginRows.map(\.layer),
            importedMargins: sharedMarginRows.map(\.interjection),
            localPlaces: localPlaces
        )
    }

    /// Plays the Margin a reply answers, with the same lead-in as tapping it anywhere else.
    func playMarginParent(_ context: MarginThreadPresentation.ParentContext) {
        switch context.parent {
        case .local:
            if let row = marginRows.first(where: { context.parent.isOwnMargin($0.interjection) }) {
                endQuietListenOnExplicitStart(itemId: row.interjection.itemId) // a Margin the listener started turns Margins on (#5689)
                _ = playMarginMoment(row)
            }
        case .imported(let id):
            if let row = sharedMarginRows.first(where: { $0.interjection.id == id }) { playSharedMarginMoment(row) }
        }
    }

    // MARK: A Margin recorded over a shared Margin, or just after, answers it (#473, owner 2026-10-25)

    /// The shared Margin a Margin started now answers: the one playing over it or heard in the last few seconds.
    func sharedMarginThisMarginAnswers() -> MarginReplyDraft? {
        guard let itemId = snapshot.itemId else { return nil }
        // An assistant's question on the card when the Margin starts is the one it answers (#6345, tie rule of #6350).
        if let shown = decisionCardReply { return shown }
        return marginCapture.sharedReplyMemory.reply(forItem: itemId, at: Date())
    }

    /// Sets the suggestion for a spoken Margin unless Reply already chose one. The recording screen says whom it answers.
    func suggestSharedMarginReply() {
        guard !marginCapture.replyChoice.canToggle, let draft = sharedMarginThisMarginAnswers() else { return }
        marginCapture.setPendingReply(draft)
    }

    /// A Margin started from the Lock Screen, headphones or a Live Activity goes through the engine without a link;
    /// once it is recording, it names its screen and takes the suggestion the same way.
    func compactRecordingBegan() {
        noteCatchUp(.recordingStarted) // only once the recording really began (#4785)
        marginCapture.setPresentationContext(RecordingPresentationContext(snapshot: snapshot, startedAt: Date()))
        suggestSharedMarginReply()
        engine?.changeReplyOfCurrentCapture(to: marginCapture.pendingReply?.link)
        startJustHeardPeek()
    }

    /// Switches the Margin being recorded or written between a reply and an independent Margin.
    func toggleReplyOfCurrentMargin() {
        if writtenMarginDraft != nil {
            marginCapture.toggleDraftReply()
            engine?.changeReplyOfCurrentCapture(to: writtenMarginDraft?.reply?.link)
            journalWrittenMarginText() // the choice is part of what a closed app must remember
        } else if marginCapture.replyChoice.canToggle {
            // Also while the microphone is still being asked for: the start reads the choice made here.
            marginCapture.toggleReplyChoice()
            engine?.changeReplyOfCurrentCapture(to: marginCapture.pendingReply?.link)
        }
    }

    /// What a reopened unfinished written Margin answers: the link its journal kept, shown with the Margin's words
    /// when that Margin is in the Library. A link whose Margin cannot be found is dropped, so the screen never
    /// saves a reply the listener cannot see.
    func restoredReplyChoice(for link: MarginReplyLink?) -> MarginReplyChoice {
        guard let link else { return MarginReplyChoice() }
        for row in sharedMarginRows {
            if let draft = MarginReplyDraft(parent: row.interjection, in: row.layer, siblings: decisionSiblings(row.layer)), draft.link == link {
                return MarginReplyChoice(suggested: draft)
            }
        }
        diagnostics["writtenMarginDraftReply"] = "dropped:parent_not_found"
        return MarginReplyChoice()
    }

    /// A saved Margin becomes independent, or a reply again (`link` is the Margin it answered). Only the link
    /// changes. The store is read and written off the main thread (#2256); Margins already shared keep the link they carried.
    func setSavedMarginReply(_ interjection: Interjection, to link: MarginReplyLink?) {
        guard let store else { return }
        let id = interjection.id, sessionId = interjection.sessionId
        Task { @MainActor [weak self] in
            do {
                let found = try await Self.offMain {
                    try store.updateReply(ofInterjection: id, sessionId: sessionId, to: link)
                }
                if !found { throw SessionKitError.persistenceFailed("margin_reply_missing") }
                self?.hangTelemetry.labels.scoped("savedMarginReply.refresh") {
                    self?.refreshSelectedItemInBackground()
                    self?.refreshMarginRowsInBackground(forItem: interjection.itemId)
                }
            } catch {
                self?.reportFailure(error, context: "Couldn't change this Margin's reply")
            }
        }
    }
}
