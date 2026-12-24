import Foundation
import SessionKit
import SessionKitPersistence
import UIKit

/// An assistant's decisions, put to the listener as stops they answer (#6345). The words, the states and what is sent back
/// are `StopDecision` and `DecisionAnswers` in SessionKit; this file answers from the card, marks a decision reached and
/// brings the screens up to date. It sits in its own file so `Gate1AppModel` does not grow.
extension Gate1AppModel {
    /// The decision the pinned card is about: a question waiting for a tap or being read, else one Skim landed on.
    private var decisionOnCard: (record: ImportedCommentaryInterjection, layer: ImportedCommentaryLayer)? {
        for prompt in [pendingImportedCommentary, playingImportedCommentary].compactMap({ $0 })
        where prompt.layer.isStopLayer && prompt.interjection.decision != nil {
            return (prompt.interjection, prompt.layer)
        }
        guard let landing = shownSilentMarginLanding, let playhead = silentMarginLandingPlayhead else { return nil }
        let shownId = landing.shownNote(playhead: playhead).marginId
        guard let row = sharedMarginRows.first(where: { $0.interjection.id == shownId && $0.layer.isStopLayer }),
              row.interjection.decision != nil else { return nil }
        return (row.interjection, row.layer)
    }

    /// The listener's own Margins on the open item from every session, the active one's newest first in line: an answer
    /// given yesterday, or before the item was added again, still answers its question (#6345).
    var decisionAnswerMargins: [Interjection] {
        var seen = Set<String>()
        return (selectedItem.interjections + selectedItem.itemOwnMargins).filter { seen.insert($0.id).inserted }
    }

    /// The stops of `layer`'s set, for a decision's "2 of 3" on the recording and writing screens. Empty for a friend's
    /// layer, which needs none.
    func decisionSiblings(_ layer: ImportedCommentaryLayer) -> [ImportedCommentaryInterjection] {
        guard layer.isStopLayer else { return [] }
        if let stored = selectedItem.importedCommentaryInterjections[layer.id], !stored.isEmpty { return stored }
        return sharedMarginRows.filter { $0.layer.id == layer.id }.map(\.interjection)
    }

    /// The answer link for a Margin started now while a question is on the card (#6345): it beats the 20 s window.
    var decisionCardReply: MarginReplyDraft? {
        guard let (record, layer) = decisionOnCard else { return nil }
        return MarginReplyDraft(parent: record, in: layer, siblings: decisionSiblings(layer))
    }

    /// A choice tapped on the card: saved as the listener's written answer at this place, tied to the question. The card
    /// stays for 5 s with "✓ Answered: …" and Undo (Design, "Choice tapped"), though the question it asked has gone.
    func answerDecisionOnCard(with choice: String) {
        guard let (record, layer) = decisionOnCard else { return }
        let asking = pinnedMarginCard
        // The card stays and says "✓ Answered: …", so no banner is drawn over its title.
        guard let saved = answerDecision(record, in: layer, words: choice, cardSaysSo: asking?.decision != nil),
              let kept = asking?.answered(with: choice, marginId: saved.marginId) else { return }
        let token = UUID()
        DecisionAnsweredCard.shared.kept = .init(
            card: kept, itemId: selectedItem.id, marginId: saved.marginId, sessionId: saved.sessionId, token: token)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(PinnedMarginCard.answerUndoSeconds))
            guard DecisionAnsweredCard.shared.kept?.token == token else { return }
            DecisionAnsweredCard.shared.kept = nil
            self?.objectWillChange.send()
        }
    }

    /// The card kept after a tap on a choice, while it is the open item's and its 5 s last (nil otherwise).
    var decisionAnsweredCard: PinnedMarginCard? {
        guard let kept = DecisionAnsweredCard.shared.kept, kept.itemId == selectedItem.id else { return nil }
        return kept.card
    }

    /// Undo on the kept card: deletes the answer just saved, and the card goes.
    func undoDecisionAnswer() {
        guard let kept = DecisionAnsweredCard.shared.kept else { return }
        DecisionAnsweredCard.shared.kept = nil
        objectWillChange.send()
        run { engine in
            snapshot = try engine.deleteInterjection(interjectionId: kept.marginId, sessionId: kept.sessionId)
            refreshSelectedItemInBackground()
            reportSuccess("Answer removed.")
        }
        refreshMarginRowsInBackground(forItem: kept.itemId)
    }

    /// Puts the kept card away (its Dismiss).
    func dismissDecisionAnsweredCard() {
        guard DecisionAnsweredCard.shared.kept != nil else { return }
        DecisionAnsweredCard.shared.kept = nil
        objectWillChange.send()
    }

    /// A choice tapped on the Margins tab's sheet (#6345 Design): the item opens at the question's place, as Answer does,
    /// and those words are saved as the written answer there.
    func answerDecisionAtItsPlace(_ record: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer, words: String) {
        guard !rejectNavigationOrSessionMutationWhileRecording("answer_decision"), layer.isStopLayer, record.decision != nil,
              moveToReplyPlace(of: record, in: layer, whenTermsAccepted: { model in
                  model.answerDecisionAtItsPlace(record, in: layer, words: words)
              }) else { return }
        answerDecision(record, in: layer, words: words)
    }

    /// Saves `words` as the listener's own written Margin answering the decision `record` (#6345). The answer is an ordinary
    /// Margin of theirs; only its `stopAnswer` link names the question, so it never travels in a packet or the export. A
    /// question being read stops first, and a card waiting for a tap goes; the source carries on.
    /// Returns the saved Margin's id and session, or nil when nothing was saved.
    @discardableResult
    func answerDecision(_ record: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer, words: String,
                        cardSaysSo: Bool = false) -> (marginId: String, sessionId: String)? {
        guard let engine, !rejectNavigationOrSessionMutationWhileRecording("answer_decision") else { return nil }
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if playingImportedCommentary?.interjection.id == record.id { stopImportedCommentaryPlayback(resumeSource: true) }
        if pendingImportedCommentary?.interjection.id == record.id { dismissPendingImportedCommentary() }
        let capture: WrittenInterjectionCapture
        do {
            capture = try engine.beginWrittenInterjection(replyTo: record.replyLink(in: layer))
            snapshot = try engine.saveWrittenInterjection(captureId: capture.id, text: text)
            // A choice on an AI's point is also a mark: its stance and the source's words stay with it (#6854).
            if let stance = record.decision?.pointStance(text) {
                try engine.keepPoint(stance, quote: record.anchorEvidence.exactText ?? "", id: capture.marginId,
                                     sessionId: capture.sessionId)
            }
        } catch {
            reportFailure(error, context: "Your answer couldn't be saved")
            return nil
        }
        markDecisionReached(record)
        refreshSelectedItemInBackground()
        refreshMarginRowsInBackground(forItem: layer.itemId)
        refreshMarks()
        AppHaptics.play(.saved)
        if cardSaysSo {
            reportSuccess("Answer saved: \(text)")
            UIAccessibility.post(notification: .announcement, argument: "Answer saved: \(text)")
        } else {
            reportConfirmation("Answer saved: \(text)", savesMargin: true)
        }
        return (capture.marginId, capture.sessionId)
    }

    /// The listener met the question (its card showed, it was read, Skim landed on it, or it was answered): with a default, that
    /// default now stands (`DecisionAnswers.State.defaultTaken`). Written once, onto the stored record, off the main thread.
    func markDecisionReached(_ record: ImportedCommentaryInterjection) {
        guard record.decision != nil, record.decision?.reachedAt == nil else { return }
        let (layerId, recordId, at) = (record.layerId, record.id, Date())
        // The screen's own stored copy, never a prompt's in-memory one (a stop's prompt is read aloud only in memory, #6474).
        if var shown = selectedItem.importedCommentaryInterjections[layerId]?.first(where: { $0.id == recordId }),
           shown.decision?.reachedAt == nil {
            shown.decision?.reachedAt = at
            selectedItem.importedCommentaryInterjections = SharedMarginHearing.replacing(shown, in: selectedItem.importedCommentaryInterjections)
        }
        guard let store else { return }
        let reader = StoreReader(store)
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try await reader.read(priority: .userInitiated) { store in
                    guard var stored = try store.loadImportedCommentaryInterjections(layerId: layerId).first(where: { $0.id == recordId }),
                          stored.decision != nil, stored.decision?.reachedAt == nil else { return }
                    stored.decision?.reachedAt = at
                    try store.saveImportedCommentaryInterjection(stored)
                }
            } catch {
                await self?.decisionReachedFailed(recordId, error)
            }
        }
    }

    // MARK: Send answers (the Manage sheet)

    /// Reads the decisions of `layer` and what was answered, then shows the Manage sheet with them (#6345). Every stop set
    /// of the same contributor on the item counts, removed ones too, so a set the assistant re-sent keeps answers to
    /// questions that kept their id. Off the main thread. The sheet comes up complete: rows that grew after it was drawn
    /// moved the buttons under them (#6478). A failed read still shows it, with Send answers off. Nothing shows if the
    /// listener moved on or another sheet came up meanwhile.
    func showManageSheet(_ sheet: GoodPartsModel.Sheet, withAnswersTo layer: ImportedCommentaryLayer) {
        guard let store else { return goodParts.sheet = sheet }
        let itemId = sheet.itemId
        let showing = goodParts.sheet?.id
        let margins = decisionAnswerMargins
        let subject = SilentMarginLanding.subject(for: layer)
        let by = DecisionAnswers.askerName(layer)
        let reader = StoreReader(store)
        Task { [weak self] in
            let rows = try? await reader.read(priority: .userInitiated) { store -> [DecisionAnswers.Row] in
                let records = try store.loadImportedCommentaryInterjections(layerId: layer.id)
                var related: [String: [ImportedCommentaryInterjection]] = [:]
                for other in try store.loadImportedCommentaryLayers(itemId: itemId)
                where other.isStopLayer && SilentMarginLanding.subject(for: other) == subject {
                    related[other.packageDigest] = try store.loadImportedCommentaryInterjections(layerId: other.id)
                }
                related[layer.packageDigest] = records
                return DecisionAnswers.rows(records: records, related: related, margins: margins)
            }
            guard let self, self.selectedItem.id == itemId, self.goodParts.sheet?.id == showing else { return }
            if let rows, !rows.isEmpty {
                self.goodParts.answers = GoodPartsModel.Answers(layerId: layer.id, by: by, rows: rows)
            }
            self.goodParts.sheet = sheet
        }
    }

    /// "Send answers to Claude": the answers as words and a JSON block, to the share sheet. Nothing else of the listening
    /// goes: no times, no places, no other Margins (Design "Send answers").
    func sendDecisionAnswers() {
        guard let answers = goodParts.answers, let sheet = goodParts.sheet else { return }
        let text = DecisionAnswers.message(
            title: sheet.title, url: selectedItem.id == sheet.itemId ? selectedItem.originalSourceURL?.absoluteString : nil,
            by: answers.by, rows: answers.rows)
        ShareFilePresenter.present(items: [text]) {}
    }

    private func decisionReachedFailed(_ recordId: String, _ error: Error) {
        diagnostics["decisionReached:\(recordId)"] = "failed:\(SafeErrorText.describe(error))"
    }
}

/// The decision card kept for 5 s after a tap on one of its choices (#6345 Design, "Choice tapped"), with the answer Undo
/// deletes. Not more `@Published` on `Gate1AppModel`: the model redraws when it is set or ends.
@MainActor
final class DecisionAnsweredCard {
    static let shared = DecisionAnsweredCard()

    struct Kept {
        let card: PinnedMarginCard
        let itemId: String
        let marginId: String
        let sessionId: String
        let token: UUID
    }

    var kept: Kept?
}
