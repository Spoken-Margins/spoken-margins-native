import Foundation
import SessionKit
import SessionKitEPUB
import SessionKitPersistence

/// The listener's Margins as comments in a copy of the Word or PDF file they added (#4338, #4595). Word is written here.
/// PDF pages are Android's job (pdfbox in Kotlin), from the same plan.
extension NotesHandlers {
    struct PlanEntry: Encodable {
        let marginId: String, sentenceText: String, precedingText: String, commentText: String
        let pageIndex: Int?
        /// "included", "transcriptPending" or "noTranscript".
        let status: String
    }
    struct Plan: Encodable {
        let title: String
        /// "pdf" or "docx"; nil when this phone has no copy of the file.
        let originalKind: String?
        let originalPath: String?
        let pageCount: Int
        let fileName: String
        let entries: [PlanEntry]
    }
    struct PlanRequest: Decodable {
        let itemId: String
        /// A file the listener picked because no original was kept.
        let chosenPath: String?
        let chosenKind: String?
    }
    struct WordExport: Decodable {
        let itemId: String; let source: String; let marginIds: [String]; let author: String; let destination: String
    }
    struct Written: Encodable { let count: Int }
    /// A PDF page as Android read it: its text, crop box and `/Rotate`.
    struct Page: Decodable { let text: String; let x: Double; let y: Double; let width: Double; let height: Double; let rotation: Int }
    /// `chosen` is true when the listener picked the file, which is then checked against the item (#4338).
    struct LocateRequest: Decodable { let itemId: String; let pages: [Page]; let chosen: Bool }
    /// `start` and `end` are UTF-16 offsets in the page's text; both nil for a note, which goes at `note`
    /// (x, y, width, height in the page's own space).
    struct Located: Encodable {
        let marginId: String; let page: Int; let start: Int?; let end: Int?; let whole: Bool; let note: [Double]?
    }

    static func commentPlan(_ context: CoreContext, itemId: String) throws -> (plan: MarginCommentPlan, item: Item, pages: Int) {
        let store = context.store
        let item = try store.loadItem(id: itemId)
        let margins = try store.loadInterjections(itemId: itemId)
        if let document = try store.loadStructuredDocument(itemId: itemId) {
            return (MarginCommentPlan.make(itemId: itemId, document: document, margins: margins), item, document.extraction.pageCount)
        }
        return (MarginCommentPlan.make(itemId: itemId, text: item.text ?? "", margins: margins), item, 0)
    }

    static func keptOriginal(_ context: CoreContext, itemId: String) -> (path: String, kind: String)? {
        let originals = ItemOriginalStore(root: context.files.appendingPathComponent("ItemOriginals", isDirectory: true))
        guard let url = originals.url(itemId: itemId), let kind = originals.kind(itemId: itemId) else { return nil }
        return (url.path, kind.rawValue)
    }

    static let commentTable: [String: CoreHandler] = [
        "notes.comments.plan": method { (input: PlanRequest) in
            let context = try CoreContext.current()
            let (plan, item, pages) = try commentPlan(context, itemId: input.itemId)
            var original = keptOriginal(context, itemId: input.itemId)
            if original == nil, let path = input.chosenPath, let kind = input.chosenKind { original = (path, kind) }
            let document: PDFCommentExportState.Document = original?.kind == "docx" ? .word : .pdf
            return Plan(
                title: item.title, originalKind: original?.kind, originalPath: original?.path, pageCount: pages,
                fileName: PDFCommentExportFileName.make(title: item.title, document: document),
                entries: plan.entries.map { entry in
                    let status = switch entry.status {
                    case .included: "included"
                    case .transcriptPending: "transcriptPending"
                    case .noTranscript: "noTranscript"
                    }
                    return PlanEntry(
                        marginId: entry.marginId, sentenceText: entry.sentenceText, precedingText: entry.precedingText,
                        commentText: entry.commentText, pageIndex: entry.pageIndex, status: status)
                })
        },
        // Android reads each PDF page's text; the iPhone's rules say where each Margin's comment goes.
        "notes.comments.locate": method { (input: LocateRequest) in
            let (plan, _, expectedPages) = try commentPlan(try CoreContext.current(), itemId: input.itemId)
            let pages = input.pages
            var spots: [String: PDFCommentExportState.Spot] = [:]
            var notesOnPage: [Int: Int] = [:]
            let located = plan.included.map { entry in
                let placement = PDFSentenceLocator.locate(
                    sentence: entry.sentenceText, hintedPage: entry.pageIndex, preceding: entry.precedingText,
                    pageCount: pages.count, pageText: { pages.indices.contains($0) ? pages[$0].text : nil })
                switch placement {
                case .pageNote(let page):
                    spots[entry.marginId] = .pageNote(page: page)
                    let slot = notesOnPage[page, default: 0]
                    notesOnPage[page] = slot + 1
                    let size = pages.indices.contains(page) ? pages[page] : nil
                    let bounds = PDFCommentGeometry.pageNoteBounds(
                        pageBounds: CGRect(x: size?.x ?? 0, y: size?.y ?? 0, width: size?.width ?? 612, height: size?.height ?? 792),
                        rotation: size?.rotation ?? 0, slot: slot)
                    return Located(
                        marginId: entry.marginId, page: page, start: nil, end: nil, whole: false,
                        note: [bounds.minX, bounds.minY, bounds.width, bounds.height].map { Double($0) })
                case .highlight(let page, let range, let whole):
                    spots[entry.marginId] = .sentence(page: page)
                    let text = pages[page].text
                    let lower = text.index(text.startIndex, offsetBy: range.lowerBound)
                    let upper = text.index(lower, offsetBy: range.count)
                    return Located(
                        marginId: entry.marginId, page: page, start: lower.utf16Offset(in: text), end: upper.utf16Offset(in: text),
                        whole: whole, note: nil)
                }
            }
            if input.chosen, let refusal = PDFOriginalCheck.evaluate(
                pickedPageCount: pages.count, expectedPageCount: expectedPages, plan: plan, spots: spots)
            {
                throw CoreFailure("wrong_file", refusal.message)
            }
            return located
        },
        "notes.comments.word": method { (input: WordExport) in
            let (plan, _, _) = try commentPlan(try CoreContext.current(), itemId: input.itemId)
            do {
                return Written(count: try WordCommentExporter.export(
                    source: URL(fileURLWithPath: input.source), plan: plan, includedIds: input.marginIds,
                    author: PDFCommentExportState.normalizedAuthor(input.author),
                    to: URL(fileURLWithPath: input.destination)))
            } catch is DocxCommentWriter.Failure {
                throw CoreFailure("unreadable", PDFCommentExportState.unreadableMessage(document: .word))
            }
        },
    ]
}
