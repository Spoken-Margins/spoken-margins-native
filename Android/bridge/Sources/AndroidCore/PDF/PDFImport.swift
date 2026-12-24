import Foundation
import SessionKit
import SessionKitPersistence

/// A PDF's glyphs from Kotlin become a Library item, the way iPhone's `importableText` (a picked file) and
/// `importDownloadedPDF` (a link or a share with an address) make one.
enum PDFImport {
    struct Input: Decodable {
        /// The PDF file, a private copy.
        let path: String
        let displayName: String
        /// Where a downloaded PDF came from.
        var sourceURL: String?
        let document: PDFDocumentInput
        /// The word list that puts back lost spaces and finds hyphenated words.
        var wordListPath: String?
    }

    static let scannedMessage = "This PDF is pictures of pages, so it has no text to read aloud. "
        + "Android can't read page pictures yet; the iPhone app can."

    static func run(_ input: Input) throws -> ImportHandlers.Outcome {
        let context = try CoreContext.current()
        let file = URL(fileURLWithPath: input.path)
        let hash = try SourceCatalogVerifier.sha256(ofFileAt: file)
        let structured: StructuredDocument
        do {
            structured = try PDFStructuredTextExtractor.structuredDocument(
                from: input.document, sourceSHA256: hash, wordListURL: input.wordListPath.map(URL.init(fileURLWithPath:)))
        } catch PDFStructuredTextExtractor.ExtractionError.noExtractableText {
            return .failed(scannedMessage)
        }
        let documentStructure = PDFDocumentStructure(
            extractionEngine: .pdfKit, analysisStatus: .partial, pageCount: input.document.pageCount, analyzedPageCount: 0,
            bibliography: PDFStructuredTextExtractor.bibliography(for: input.document))
        var title = PDFStructuredTextExtractor.itemTitle(for: input.document, structured: structured)
        let stem = (input.displayName as NSString).deletingPathExtension
        let outcome: ImportHandlers.Outcome
        if let address = input.sourceURL {
            let decoded = stem.removingPercentEncoding ?? stem
            let fileTitle = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
            let handoff = BrowserTextHandoff(
                captureMode: .markdownFile,
                source: BrowserTextSource(url: address, title: title ?? (fileTitle.isEmpty ? "Shared PDF" : fileTitle)),
                text: structured.text, contentFormat: .plainText, documentStructure: documentStructure)
            let item = try ImportHandlers.engine(context.store).importBrowserTextInBackground(handoff, structuredDocument: structured)
            outcome = .added(item.id, title: item.title)
        } else {
            title = MeetingDocTitle.shortTitle(forFileName: input.displayName) ?? title
            // The builder names an untitled PDF after its file.
            let named = URL(fileURLWithPath: input.displayName)
            let prepared = try SourceFileItemBuilder.prepare(
                ImportedSourceText(text: structured.text, documentStructure: documentStructure, structuredDocument: structured, title: title),
                fileURL: named, itemId: SourceFileItemBuilder.newItemId(fileName: input.displayName), createdAt: Date())
            outcome = try ImportHandlers.save(prepared, context: context)
        }
        if outcome.alreadyHere != true, let id = outcome.itemId {
            // iPhone keeps the original beside the item (#4338). The item is saved either way.
            let store = ImportHandlers.originals(context)
            if let staged = try? store.stage(copying: file, itemId: id, kind: .pdf) { _ = try? store.commit(staged) }
        }
        var reply = outcome
        if let id = outcome.itemId {
            reply.floats = (try context.store.loadStructuredDocument(itemId: id))?.floats
                .prefix(PDFClipLocator.maximumFloatsPerDocument).map {
                    ImportHandlers.PageRegion(id: $0.id, pageIndex: $0.pageIndex, x: $0.bounds.x, y: $0.bounds.y,
                                         width: $0.bounds.width, height: $0.bounds.height)
                }
        }
        return reply
    }
}
