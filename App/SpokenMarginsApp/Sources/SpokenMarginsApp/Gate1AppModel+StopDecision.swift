import Foundation
import SessionKit
import SessionKitPersistence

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

    /// The answer link for a Margin started now while a question is on the card (#6345): it beats the 20 s window.
    var decisionCardReply: MarginReplyDraft? {
        guard let (record, layer) = decisionOnCard else { return nil }
        return MarginReplyDraft(parent: record, in: layer)
    }

    /// A choice tapped on the card: saved as the listener's written answer at this place, tied to the question.
    func answerDecisionOnCard(with choice: String) {
        guard let (record, layer) = decisionOnCard else { return }
        answerDecision(record, in: layer, words: choice)
    }

    /// Saves `words` as the listener's own written Margin answering the decision `record` (#6345). The answer is an ordinary
    /// Margin of theirs; only its `stopAnswer` link names the question, so it never travels in a packet or the export. A
    /// question being read stops first, and a card waiting for a tap goes; the source carries on.
    func answerDecision(_ record: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer, words: String) {
        guard let engine, !rejectNavigationOrSessionMutationWhileRecording("answer_decision") else { return }
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if playingImportedCommentary?.interjection.id == record.id { stopImportedCommentaryPlayback(resumeSource: true) }
        if pendingImportedCommentary?.interjection.id == record.id { dismissPendingImportedCommentary() }
        do {
            let capture = try engine.beginWrittenInterjection(replyTo: record.replyLink(in: layer))
            snapshot = try engine.saveWrittenInterjection(captureId: capture.id, text: text)
        } catch {
            reportFailure(error, context: "Your answer couldn't be saved")
            return
        }
        markDecisionReached(record)
        refreshSelectedItemInBackground()
        refreshMarginRowsInBackground(forItem: layer.itemId)
        AppHaptics.play(.saved)
        reportConfirmation("Answer saved: \(text)", savesMargin: true)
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

    /// Reads the decisions of `layer` and what was answered, for the Manage sheet (#6345). Every stop set of the same
    /// contributor on the item counts, removed ones too, so a set the assistant re-sent keeps answers to questions that kept
    /// their id. Off the main thread; the sheet shows the rows when they land, if it still manages `layer`.
    func loadDecisionAnswers(for layer: ImportedCommentaryLayer, itemId: String) {
        goodParts.answers = nil
        guard let store, layer.isStopLayer else { return }
        let margins = decisionAnswerMargins
        let subject = SilentMarginLanding.subject(for: layer)
        let by = subject.name ?? "your AI"
        let reader = StoreReader(store)
        Task { [weak self] in
            let rows = try? await reader.read(priority: .userInitiated) { store -> [DecisionAnswers.Row] in
                let records = try store.loadImportedCommentaryInterjections(layerId: layer.id)
                guard records.contains(where: { $0.decision != nil }) else { return [] }
                var related: [String: [ImportedCommentaryInterjection]] = [:]
                for other in try store.loadImportedCommentaryLayers(itemId: itemId)
                where other.isStopLayer && SilentMarginLanding.subject(for: other) == subject {
                    related[other.packageDigest] = try store.loadImportedCommentaryInterjections(layerId: other.id)
                }
                related[layer.packageDigest] = records
                return DecisionAnswers.rows(records: records, related: related, margins: margins)
            }
            guard let self, let rows, !rows.isEmpty,
                  case .manage(let managed)? = self.goodParts.sheet?.phase, managed.layerId == layer.id else { return }
            self.goodParts.answers = GoodPartsModel.Answers(layerId: layer.id, by: by, rows: rows)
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
