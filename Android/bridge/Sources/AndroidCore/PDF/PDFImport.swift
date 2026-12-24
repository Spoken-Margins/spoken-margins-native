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
        /// Whether each page draws a picture, which tells a stamp over a scan from a short page of words.
        var drawsPicture: [Bool]?
        /// The lines Kotlin's recognizer read on the pages `ocr` asked for, keyed by page index.
        var recognized: [String: [RecognizedLine]]?
    }

    /// One recognized line, where it sits as fractions of its page, origin bottom left.
    struct RecognizedLine: Decodable {
        let text: String
        let x: Double, y: Double, width: Double, height: Double
    }

    static let scannedMessage = "No readable text was found in this PDF."

    static func run(_ input: Input) throws -> ImportHandlers.Outcome {
        let context = try CoreContext.current()
        let file = URL(fileURLWithPath: input.path)
        let hash = try SourceCatalogVerifier.sha256(ofFileAt: file)
        // iPhone's choice of the pages to read from their pictures (#6408).
        let pictures = ScannedPDFText.pagesToRecognize(
            textLayerByPage: input.document.pages.map(\.string), drawsPictureByPage: input.drawsPicture ?? [])
        if !pictures.isEmpty, input.recognized == nil {
            var reply = ImportHandlers.Outcome(status: "ocr", path: input.path)
            reply.pages = pictures
            return reply
        }
        let wordList = input.wordListPath.map(URL.init(fileURLWithPath:))
        let structured: StructuredDocument
        var documentStructure = PDFDocumentStructure(
            extractionEngine: .pdfKit, analysisStatus: .partial, pageCount: input.document.pageCount, analyzedPageCount: 0,
            bibliography: PDFStructuredTextExtractor.bibliography(for: input.document))
        do {
            if pictures.isEmpty {
                structured = try PDFStructuredTextExtractor.structuredDocument(
                    from: input.document, sourceSHA256: hash, wordListURL: wordList)
            } else {
                let read = Dictionary(uniqueKeysWithValues: (input.recognized ?? [:]).compactMap { key, lines in
                    Int(key).map { page in
                        (page, lines.map {
                            ScannedPDFText.RecognizedLine(
                                text: $0.text, bounds: PDFNormalizedRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height))
                        })
                    }
                })
                structured = try scanned(input.document, read: read, pages: pictures, sha256: hash, wordList: wordList)
                // The case's name is Apple's; it means the words were recognized from pictures, and iPhone reads it.
                documentStructure = PDFDocumentStructure(
                    extractionEngine: .appleVision, analysisStatus: read.count == pictures.count ? .complete : .partial,
                    pageCount: input.document.pageCount, analyzedPageCount: read.count,
                    bibliography: documentStructure.bibliography)
            }
        } catch PDFStructuredTextExtractor.ExtractionError.noExtractableText {
            return .failed(scannedMessage)
        }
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

    /// iPhone's `scannedExtraction`, after the recognizer: pages with a text layer keep it (a typed cover).
    static func scanned(
        _ document: PDFDocumentInput, read: [Int: [ScannedPDFText.RecognizedLine]], pages: [Int], sha256: String, wordList: URL?
    ) throws -> StructuredDocument {
        let textLayer = pages.count == document.pageCount
            ? [] : ((try? PDFStructuredTextExtractor.structuredLines(from: document, wordListURL: wordList)) ?? [])
        let recognized = ScannedPDFText.documentLines(recognizedPages: read)
        let byPage = Dictionary(grouping: recognized, by: { $0.pageIndex ?? -1 })
        let joined = byPage.keys.sorted().flatMap { page -> [StructuredDocumentLine] in
            var lines = byPage[page] ?? []
            PDFStructuredTextExtractor.markSoftHyphens(&lines, isWord: PDFStructuredTextExtractor.dictionary(wordList))
            return lines
        }
        let lines = ScannedPDFText.merge(textLayer: textLayer, recognized: joined, recognizedPages: Set(read.keys))
        guard lines.contains(where: { ![.pageHeader, .pageFooter].contains($0.role) && !$0.text.isEmpty }) else {
            throw PDFStructuredTextExtractor.ExtractionError.noExtractableText
        }
        return StructuredDocumentBuilder.build(
            lines: lines, engine: "pdfbox_tesseract", version: PDFStructuredTextExtractor.structuredExtractionVersion,
            pageCount: document.pageCount, sourceSHA256: sha256, segmentPerPage: true)
    }
}
