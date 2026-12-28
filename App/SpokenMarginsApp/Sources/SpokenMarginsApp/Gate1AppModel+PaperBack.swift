import Foundation
import SessionKit
import SwiftUI

/// "Send the paper back" (#5603). The rules live in SessionKit (`PaperBack`, `NextMarginPillState.EndShare.paperBack`,
/// `SessionEngine.setFeedbackPaper`, `markPaperSentBack`, `fixMarginWords`); this file reads what the pill needs from
/// state the model already holds (no disk), and carries the listener's taps to the engine.
extension Gate1AppModel {
    /// Whether the end pill offers "Send the paper back" for `itemId`: the open item, marked as someone else's paper, a
    /// PDF or Word file by its Library row, not an assignment sheet, with an own Margin made since it was last sent.
    func offersPaperBack(itemId: String) -> Bool {
        guard !itemId.isEmpty, selectedItem.id == itemId, selectedItem.feedbackPaper,
              let row = libraryItems.first(where: { $0.id == itemId })
        else { return false }
        let times = ownMargins(itemId: itemId)
            .filter { $0.status == "active" && $0.targetType == .item }
            .map(\.createdAt)
        return PaperBack.offers(
            isFeedbackPaper: true,
            isDocument: PaperBack.isDocument(
                mediaType: row.mediaType, sourceReference: row.sourceReference, sourceReferenceType: row.sourceReferenceType),
            isAssignment: isAssignmentSheet(itemId: itemId),
            ownMarginTimes: times, sentBackAt: selectedItem.paperSentBackAt)
    }

    /// A student's assignment sheet (#6007) never offers a commented copy. #6007 adds the mark
    /// (`ItemCollection.isAssignment(itemId:in:)`); until it lands on `main` no item is one.
    func isAssignmentSheet(itemId: String) -> Bool { false }

    /// "Their paper" (the first-run door, or the item's ⋯ toggle): marks the item as someone else's paper, or takes the
    /// mark off. From then on its Margins and passages stay out of the notes folder, Readwise and Zotero.
    func setFeedbackPaper(itemId: String, _ on: Bool) {
        guard !itemId.isEmpty else { return }
        run { engine in try engine.setFeedbackPaper(itemId: itemId, on) }
        if selectedItem.id == itemId { selectedItem.feedbackPaper = on }
        if on { FirstRunPathStore().markedTheirPaper() } // #6008: marking "Their paper" switches to Give feedback
    }

    /// The share sheet reported the copy sent: the pill waits for a newer Margin.
    func markPaperSentBack(itemId: String) {
        guard !itemId.isEmpty else { return }
        var sentAt: Date?
        run { engine in sentAt = try engine.markPaperSentBack(itemId: itemId)?.paperSentBackAt }
        if selectedItem.id == itemId, let sentAt { selectedItem.paperSentBackAt = sentAt }
    }

    /// "Fix the words": the corrected words become the Margin's shown words (the transcript and recording stay).
    /// Returns whether they were saved; `basedOn` is what the editor opened with.
    @discardableResult
    func fixMarginWords(_ margin: Interjection, text: String, basedOn: String) -> Bool {
        var written = false
        run { engine in
            written = try engine.fixMarginWords(interjectionId: margin.id, sessionId: margin.sessionId, text: text, basedOn: basedOn)
        }
        if written { marginWordsChanged(itemId: margin.itemId) }
        return written
    }

    /// The pill's tap: opens the comment export sheet in its "Send the paper back" mode for the open item. The kept
    /// original decides PDF or Word; a PDF this iPhone has no copy of opens on the sheet's own "Choose the PDF" card.
    func openPaperBack() {
        let id = selectedItem.id, title = selectedItem.title, reference = selectedItem.externalReference
        guard !id.isEmpty else { return }
        Task { @MainActor in
            let kept = await keptOriginal(itemId: id)
            guard selectedItem.id == id else { return }
            // The kept copy's kind, else the file's name: a Word paper with no copy on this iPhone must not open asking
            // for a PDF. A Word document has no "Choose" card, so with no copy there is nothing to send back from.
            let namedWord = PaperBack.isWord(libraryItems.first(where: { $0.id == id })?.sourceReference)
            let isWord = kept.map { $0.kind == .docx } ?? namedWord
            let document: PDFCommentExportState.Document = isWord ? .word : .pdf
            if isWord, kept == nil {
                presentFeedback(UserFeedbackEvent(kind: .error, message: "This iPhone no longer has the Word file. Add it again from Files to send it back."))
                return
            }
            PaperBackPresenter.shared.export = PDFCommentExportModel(
                itemId: id, itemTitle: title, sourceReference: reference, original: kept?.url, margins: ownMargins(itemId: id), store: store,
                originals: try? pdfOriginalStore(), document: document)
        }
    }
}

/// The "Send the paper back" sheet the end pill opens (#5603). Held apart from the model so the pill, which comes and
/// goes with playback, never owns the sheet: the player shows it with `.paperBackSheet()`.
@MainActor
final class PaperBackPresenter: ObservableObject {
    static let shared = PaperBackPresenter()
    @Published var export: PDFCommentExportModel?
}

extension View {
    /// Presents the "Send the paper back" sheet when the end pill asks for it (#5603).
    func paperBackSheet(model: Gate1AppModel) -> some View {
        modifier(PaperBackSheetHost(model: model))
    }
}

private struct PaperBackSheetHost: ViewModifier {
    @ObservedObject var model: Gate1AppModel
    @ObservedObject private var presenter = PaperBackPresenter.shared

    func body(content: Content) -> some View {
        content.trackedSheet(item: $presenter.export) { export in
            PDFCommentExportSheet(export: export, purpose: .paperBack) { count in
                model.markPaperSentBack(itemId: export.exportedItemId)
                model.presentFeedback(UserFeedbackEvent(kind: .success, message: PDFCommentExportState.doneMessage(count: count)))
            }
            .environmentObject(model)
        }
    }
}
