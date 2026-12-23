import Foundation
import PDFKit
import SessionKit
import SessionKitPersistence
import UIKit
import Vision

struct NativePDFImportExtraction: Sendable {
    var markdown: String
    var documentStructure: PDFDocumentStructure
}

/// Extraction v2 (C1 M3): the I13 document new PDF imports are built from, and
/// the title v1 would have given the item (so a re-import finds the same item).
struct NativePDFStructuredImport: Sendable {
    var document: StructuredDocument
    var title: String?
    var documentStructure: PDFDocumentStructure
    /// The PDF's bytes when the import read them whole, so the import path can keep the original (#4338). The document's
    /// `extraction.sourceSHA256` is the hash of these bytes.
    var originalData: Data?
    /// JPEG pictures of the document's tables and figures by float id (#3895), cut now because the PDF is not kept.
    /// The importer saves them under the item once it has an id, and only for the floats its stored document has.
    var clips: [String: Data] = [:]
}

/// Keeps PDFKit's exact embedded text and authored outline as the canonical
/// document, then augments it with Vision's on-device layout recognition on
/// iOS 26. Pages are rendered and recognized one at a time to bound memory.
enum NativePDFDocumentExtractor {
    private static let maximumAnalyzedPageCount = 160
    private static let maximumRenderedDimension: CGFloat = 1_800

    private struct RecognizedPageLayout {
        var title: String?
        var paragraphs: [(text: String, bounds: CGRect)]
        var tables: [PDFDocumentTable]
    }

    static func extract(from url: URL) async throws -> NativePDFImportExtraction {
        guard let document = PDFDocument(url: url) else {
            throw PDFStructuredTextExtractor.ExtractionError.unreadableDocument
        }
        return try await extract(from: document)
    }

    static func extract(from data: Data) async throws -> NativePDFImportExtraction {
        guard let document = PDFDocument(data: data) else {
            throw PDFStructuredTextExtractor.ExtractionError.unreadableDocument
        }
        return try await extract(from: document)
    }

    /// Returns embedded PDF text and authored/visual headings without waiting
    /// for Vision document analysis. Import paths use this bounded first pass
    /// so even a large PDF becomes navigable and playable immediately.
    static func extractBaseline(from url: URL) throws -> NativePDFImportExtraction {
        guard let document = PDFDocument(url: url) else {
            throw PDFStructuredTextExtractor.ExtractionError.unreadableDocument
        }
        return try baselineExtraction(from: document)
    }

    static func extractBaseline(from data: Data) throws -> NativePDFImportExtraction {
        guard let document = PDFDocument(data: data) else {
            throw PDFStructuredTextExtractor.ExtractionError.unreadableDocument
        }
        return try baselineExtraction(from: document)
    }

    /// Extracts from a file on disk, which PDFKit reads as it needs (a batch of large PDFs never holds their bytes). The
    /// caller hashes the same file (`SourceCatalogVerifier.sha256(ofFileAt:)`) and passes it, so the document records the
    /// hash of the file that is kept (#4338). Nil records none.
    /// `scannedPageProgress` hears (page being read, pages to read) while a scanned PDF's pages are read (#6408).
    static func extractStructured(
        fromFile url: URL, sourceSHA256: String?, scannedPageProgress: ScannedPageProgress? = nil
    ) throws -> NativePDFStructuredImport {
        guard let document = PDFDocument(url: url) else {
            throw PDFStructuredTextExtractor.ExtractionError.unreadableDocument
        }
        return try structuredExtraction(
            from: document, originalData: nil, sourceSHA256: sourceSHA256, scannedPageProgress: scannedPageProgress)
    }

    /// Extracts from bytes already in memory (a downloaded PDF), and hands them back to be kept (#4338).
    static func extractStructured(from data: Data) throws -> NativePDFStructuredImport {
        guard let document = PDFDocument(data: data) else {
            throw PDFStructuredTextExtractor.ExtractionError.unreadableDocument
        }
        return try structuredExtraction(from: document, originalData: data, sourceSHA256: PDFOriginalStore.sha256(of: data))
    }

    typealias ScannedPageProgress = @Sendable (_ page: Int, _ of: Int) -> Void

    private static func structuredExtraction(
        from document: PDFDocument, originalData: Data?, sourceSHA256: String?, scannedPageProgress: ScannedPageProgress? = nil
    ) throws -> NativePDFStructuredImport {
        let scannedPages = pagesToReadFromPictures(in: document)
        guard scannedPages.isEmpty else {
            return try scannedExtraction(
                from: document, pages: scannedPages, originalData: originalData, sourceSHA256: sourceSHA256,
                progress: scannedPageProgress)
        }
        let structured = try PDFStructuredTextExtractor.structuredDocument(from: document, sourceSHA256: sourceSHA256)
        return NativePDFStructuredImport(
            document: structured,
            title: PDFStructuredTextExtractor.itemTitle(for: document, structured: structured),
            documentStructure: PDFDocumentStructure(
                extractionEngine: .pdfKit,
                analysisStatus: .partial,
                pageCount: document.pageCount,
                analyzedPageCount: 0,
                bibliography: PDFStructuredTextExtractor.bibliography(for: document)
            ),
            originalData: originalData,
            clips: structured.floats.isEmpty ? [:] : PDFClipRenderer.clips(for: structured.floats, in: document)
        )
    }

    /// The pages of a scanned PDF to read from their pictures (#6408), by `ScannedPDFText.pagesToRecognize`. Stops
    /// counting once more than half the pages have a text layer, so a long PDF of text pays for only half its pages.
    static func pagesToReadFromPictures(in document: PDFDocument) -> [Int] {
        var texts: [String?] = []
        var pictures: [Bool] = []
        var textPages = 0
        for pageIndex in 0..<document.pageCount {
            let page = document.page(at: pageIndex)
            let text = page?.string
            texts.append(text)
            let count = ScannedPDFText.textLayerCharacterCount(text)
            // Only a short page with some text needs the picture check: it tells a stamp over a scan from a short page
            // of words (#6603). An empty page is read anyway, and a long one never.
            pictures.append(count > 0 && count < ScannedPDFText.minimumTextLayerCharacters && page.map(drawsPicture) == true)
            if count >= ScannedPDFText.minimumTextLayerCharacters {
                textPages += 1
                if textPages * 2 > document.pageCount { return [] }
            }
        }
        return ScannedPDFText.pagesToRecognize(textLayerByPage: texts, drawsPictureByPage: pictures)
    }

    /// Whether a page draws an image: an image XObject in its resources (inherited from its page tree too), or in a
    /// form it draws, a few forms deep. A scan is one picture per page; a page of typed words has none.
    static func drawsPicture(_ page: PDFPage) -> Bool {
        guard var owner = page.pageRef?.dictionary else { return false }
        // Resources a page doesn't carry itself come from its parent in the page tree.
        for _ in 0..<8 {
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(owner, "Resources", &resources), resources != nil {
                return resourcesDrawPicture(owner, depth: 0)
            }
            var parent: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(owner, "Parent", &parent), let parent else { return false }
            owner = parent
        }
        return false
    }

    /// A scanned PDF (#6408): each picture page is drawn and read on the device, one at a time so memory stays flat on
    /// a long scan, and the words become the document, page by page. Pages with a text layer keep it (a typed cover).
    private static func scannedExtraction(
        from document: PDFDocument, pages: [Int], originalData: Data?, sourceSHA256: String?, progress: ScannedPageProgress?
    ) throws -> NativePDFStructuredImport {
        let textLayer = pages.count == document.pageCount
            ? [] : ((try? PDFStructuredTextExtractor.structuredLines(from: document)) ?? [])
        var recognizedPages: [Int: [ScannedPDFText.RecognizedLine]] = [:]
        var readCount = 0
        for (position, pageIndex) in pages.enumerated() {
            progress?(position + 1, pages.count)
            // A hot phone gets a breath between pages rather than a refusal: the listener asked for this import.
            if [.serious, .critical].contains(ProcessInfo.processInfo.thermalState) { Thread.sleep(forTimeInterval: 1) }
            guard let page = document.page(at: pageIndex), let lines = recognizedLines(on: page) else { continue }
            readCount += 1
            recognizedPages[pageIndex] = lines
        }
        // A word split at a line end is joined within its page; a page starts its own passage, so never across pages.
        let recognized = ScannedPDFText.documentLines(recognizedPages: recognizedPages)
        let byPage = Dictionary(grouping: recognized, by: { $0.pageIndex ?? -1 })
        let joined = byPage.keys.sorted().flatMap { page -> [StructuredDocumentLine] in
            var lines = byPage[page] ?? []
            PDFStructuredTextExtractor.markSoftHyphens(&lines)
            return lines
        }
        // A page that could not be read keeps whatever text layer it had.
        let lines = ScannedPDFText.merge(textLayer: textLayer, recognized: joined, recognizedPages: Set(recognizedPages.keys))
        guard lines.contains(where: { ![.pageHeader, .pageFooter].contains($0.role) && !$0.text.isEmpty }) else {
            throw PDFStructuredTextExtractor.ExtractionError.noExtractableText
        }
        let structured = StructuredDocumentBuilder.build(
            lines: lines, engine: "pdfkit_vision", version: PDFStructuredTextExtractor.structuredExtractionVersion,
            pageCount: document.pageCount, sourceSHA256: sourceSHA256, segmentPerPage: true)
        return NativePDFStructuredImport(
            document: structured,
            title: PDFStructuredTextExtractor.itemTitle(for: document, structured: structured),
            documentStructure: PDFDocumentStructure(
                extractionEngine: .appleVision,
                analysisStatus: readCount == pages.count ? .complete : .partial,
                pageCount: document.pageCount,
                analyzedPageCount: readCount,
                bibliography: PDFStructuredTextExtractor.bibliography(for: document)
            ),
            originalData: originalData,
            clips: structured.floats.isEmpty ? [:] : PDFClipRenderer.clips(for: structured.floats, in: document)
        )
    }

    /// The lines Vision reads on one page's picture, nil when the page could not be drawn or read.
    private static func recognizedLines(on page: PDFPage) -> [ScannedPDFText.RecognizedLine]? {
        autoreleasepool {
            guard let cgImage = renderedImage(for: page)?.cgImage else { return nil }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            do {
                try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
            } catch {
                return nil
            }
            return (request.results ?? []).compactMap { observation in
                guard let text = cleaned(observation.topCandidates(1).first?.string), !text.isEmpty else { return nil }
                let box = observation.boundingBox
                return ScannedPDFText.RecognizedLine(
                    text: text,
                    bounds: PDFNormalizedRect(x: box.minX, y: box.minY, width: box.width, height: box.height))
            }
        }
    }

    static func tableAnnouncement(pageIndex: Int, rowCount: Int, columnCount: Int) -> String {
        let rowLabel = rowCount == 1 ? "row" : "rows"
        let columnLabel = columnCount == 1 ? "column" : "columns"
        return "Table on page \(pageIndex + 1), with \(rowCount) \(rowLabel) and \(columnCount) \(columnLabel). Skipped during listening."
    }

    static func enhancedAnalysisShouldPause(lowPowerMode: Bool, thermalState: ProcessInfo.ThermalState) -> Bool {
        guard !lowPowerMode else { return true }
        switch thermalState {
        case .serious, .critical:
            return true
        case .nominal, .fair:
            return false
        @unknown default:
            return true
        }
    }

    static func preferredCellText(recognized: String, exactPDFText: String?) -> String {
        guard let exactPDFText = cleaned(exactPDFText), !exactPDFText.isEmpty else { return recognized }
        guard !recognized.isEmpty else { return exactPDFText }
        let recognizedTokens = recognized.split(whereSeparator: \.isWhitespace).count
        let exactTokens = exactPDFText.split(whereSeparator: \.isWhitespace).count
        // Cell rectangles can clip a final glyph or cover a merged neighbor.
        // Use embedded text only when it is at least as complete as OCR and
        // describes the same number of lexical fields.
        guard exactTokens == recognizedTokens,
              exactPDFText.count >= recognized.count else {
            return recognized
        }
        return exactPDFText
    }

    private static func extract(from document: PDFDocument) async throws -> NativePDFImportExtraction {
        let baselineMarkdown = try? PDFStructuredTextExtractor.markdown(from: document)

        let processInfo = ProcessInfo.processInfo
        if enhancedAnalysisShouldPause(
            lowPowerMode: processInfo.isLowPowerModeEnabled,
            thermalState: processInfo.thermalState
        ) {
            guard let baselineMarkdown else {
                throw PDFStructuredTextExtractor.ExtractionError.noExtractableText
            }
            return NativePDFImportExtraction(
                markdown: baselineMarkdown,
                documentStructure: PDFDocumentStructure(
                    extractionEngine: .pdfKit,
                    analysisStatus: .resourceConstrained,
                    pageCount: document.pageCount,
                    analyzedPageCount: 0,
                    bibliography: PDFStructuredTextExtractor.bibliography(for: document)
                )
            )
        }

        return try await enhancedExtraction(from: document, baselineMarkdown: baselineMarkdown)
    }

    private static func baselineExtraction(from document: PDFDocument) throws -> NativePDFImportExtraction {
        NativePDFImportExtraction(
            markdown: try PDFStructuredTextExtractor.markdown(from: document),
            documentStructure: PDFDocumentStructure(
                extractionEngine: .pdfKit,
                analysisStatus: .partial,
                pageCount: document.pageCount,
                analyzedPageCount: 0,
                bibliography: PDFStructuredTextExtractor.bibliography(for: document)
            )
        )
    }

    private static func enhancedExtraction(
        from document: PDFDocument,
        baselineMarkdown: String?
    ) async throws -> NativePDFImportExtraction {
        let pageLimit = min(document.pageCount, maximumAnalyzedPageCount)
        var analyzedPageCount = 0
        var failedPageCount = 0
        var stoppedForResources = false
        var recognizedPages: [Int: RecognizedPageLayout] = [:]
        var allTables: [PDFDocumentTable] = []
        var pageTitles: [PDFDocumentPageTitle] = []
        var tableRegionsByPage: [Int: [PDFDetectedTableRegion]] = [:]
        var request = RecognizeDocumentsRequest()
        request.barcodeDetectionOptions.enabled = false
        request.textRecognitionOptions.automaticallyDetectLanguage = true
        request.textRecognitionOptions.useLanguageCorrection = true

        for pageIndex in 0..<pageLimit {
            try Task.checkCancellation()
            let processInfo = ProcessInfo.processInfo
            if enhancedAnalysisShouldPause(
                lowPowerMode: processInfo.isLowPowerModeEnabled,
                thermalState: processInfo.thermalState
            ) {
                stoppedForResources = true
                break
            }
            guard let page = document.page(at: pageIndex),
                  let image = renderedImage(for: page),
                  let cgImage = image.cgImage else {
                failedPageCount += 1
                continue
            }

            do {
                let observations = try await request.perform(on: cgImage)
                analyzedPageCount += 1
                guard let observation = observations.max(by: { $0.confidence < $1.confidence }) else {
                    continue
                }

                let container = observation.document
                let tables = container.tables.enumerated().map { tableIndex, table in
                    structuredTable(
                        from: table,
                        page: page,
                        pageIndex: pageIndex,
                        tableIndex: tableIndex
                    )
                }
                let title = cleaned(container.title?.transcript)
                if let title, !title.isEmpty {
                    pageTitles.append(PDFDocumentPageTitle(pageIndex: pageIndex, text: title))
                }
                let paragraphs = container.paragraphs.compactMap { paragraph -> (String, CGRect)? in
                    let text = cleaned(paragraph.transcript)
                    guard let text, !text.isEmpty else { return nil }
                    return (text, paragraph.boundingRegion.boundingBox.cgRect)
                }
                recognizedPages[pageIndex] = RecognizedPageLayout(
                    title: title,
                    paragraphs: paragraphs,
                    tables: tables
                )
                allTables.append(contentsOf: tables)

                // PDFKit page and Vision normalized coordinates both use a
                // lower-left origin for an upright page. Rotated pages retain
                // their structure, but do not suppress exact text until that
                // transform can be proven rather than guessed.
                if page.rotation % 360 == 0 {
                    let cropBounds = page.bounds(for: .cropBox)
                    tableRegionsByPage[pageIndex] = tables.map { table in
                        PDFDetectedTableRegion(
                            bounds: denormalized(table.bounds, in: cropBounds),
                            replacementText: tableAnnouncement(
                                pageIndex: pageIndex,
                                rowCount: table.rowCount,
                                columnCount: table.columnCount
                            )
                        )
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failedPageCount += 1
            }
        }

        let status: PDFDocumentAnalysisStatus
        if stoppedForResources {
            status = .resourceConstrained
        } else if analyzedPageCount == 0 {
            status = .failed
        } else if failedPageCount > 0 || pageLimit < document.pageCount {
            status = .partial
        } else {
            status = .complete
        }
        let structure = PDFDocumentStructure(
            extractionEngine: analyzedPageCount > 0 ? .appleVision : .pdfKit,
            analysisStatus: status,
            pageCount: document.pageCount,
            analyzedPageCount: analyzedPageCount,
            tables: allTables,
            pageTitles: pageTitles,
            bibliography: PDFStructuredTextExtractor.bibliography(for: document)
        )

        if baselineMarkdown != nil {
            return NativePDFImportExtraction(
                markdown: try PDFStructuredTextExtractor.markdown(
                    from: document,
                    tableRegionsByPage: tableRegionsByPage
                ),
                documentStructure: structure
            )
        }

        let recognizedMarkdown = markdownFromRecognizedPages(recognizedPages)
        guard !recognizedMarkdown.isEmpty else {
            throw PDFStructuredTextExtractor.ExtractionError.noExtractableText
        }
        return NativePDFImportExtraction(markdown: recognizedMarkdown, documentStructure: structure)
    }

    private static func renderedImage(for page: PDFPage) -> UIImage? {
        let bounds = page.bounds(for: .cropBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let longestSide = max(bounds.width, bounds.height)
        let scale = min(2, maximumRenderedDimension / longestSide)
        let size = CGSize(
            width: max(1, bounds.width * scale),
            height: max(1, bounds.height * scale)
        )
        return page.thumbnail(of: size, for: .cropBox)
    }

    private static func structuredTable(
        from table: DocumentObservation.Container.Table,
        page: PDFPage,
        pageIndex: Int,
        tableIndex: Int
    ) -> PDFDocumentTable {
        var seenCells = Set<String>()
        var cells: [PDFDocumentTableCell] = []
        for row in table.rows {
            for cell in row {
                let recognizedText = cleaned(cell.content.text.transcript) ?? ""
                let exactText = exactPDFText(
                    in: cell.content.boundingRegion.boundingBox.cgRect,
                    page: page
                )
                let text = preferredCellText(recognized: recognizedText, exactPDFText: exactText)
                let key = "\(cell.rowRange.lowerBound):\(cell.rowRange.upperBound):\(cell.columnRange.lowerBound):\(cell.columnRange.upperBound):\(text)"
                guard seenCells.insert(key).inserted else { continue }
                cells.append(PDFDocumentTableCell(
                    rowStart: cell.rowRange.lowerBound,
                    rowEnd: cell.rowRange.upperBound,
                    columnStart: cell.columnRange.lowerBound,
                    columnEnd: cell.columnRange.upperBound,
                    text: text
                ))
            }
        }
        let bounds = table.boundingRegion.boundingBox.cgRect
        return PDFDocumentTable(
            id: "pdf-table-page-\(pageIndex + 1)-\(tableIndex + 1)",
            pageIndex: pageIndex,
            rowCount: table.rows.count,
            columnCount: table.columns.count,
            bounds: PDFNormalizedRect(
                x: bounds.minX,
                y: bounds.minY,
                width: bounds.width,
                height: bounds.height
            ),
            cells: cells
        )
    }

    private static func exactPDFText(in normalizedBounds: CGRect, page: PDFPage) -> String? {
        guard page.rotation % 360 == 0 else { return nil }
        let cropBounds = page.bounds(for: .cropBox)
        let pageBounds = CGRect(
            x: cropBounds.minX + (normalizedBounds.minX * cropBounds.width),
            y: cropBounds.minY + (normalizedBounds.minY * cropBounds.height),
            width: normalizedBounds.width * cropBounds.width,
            height: normalizedBounds.height * cropBounds.height
        )
        guard let selected = cleaned(page.selection(for: pageBounds)?.string),
              !selected.isEmpty else {
            return nil
        }
        return selected
    }

    private static func denormalized(_ normalized: PDFNormalizedRect, in pageBounds: CGRect) -> CGRect {
        CGRect(
            x: pageBounds.minX + (normalized.x * pageBounds.width),
            y: pageBounds.minY + (normalized.y * pageBounds.height),
            width: normalized.width * pageBounds.width,
            height: normalized.height * pageBounds.height
        )
    }

    private static func markdownFromRecognizedPages(_ pages: [Int: RecognizedPageLayout]) -> String {
        var output: [String] = []
        var emittedDocumentTitle = false
        var narratedTitleKeys = Set<String>()
        for pageIndex in pages.keys.sorted() {
            guard let page = pages[pageIndex] else { continue }
            if let title = page.title, !title.isEmpty {
                // A per-page Vision title is useful evidence, but is not an
                // authored chapter boundary. Only the first becomes the OCR
                // document title; later titles remain ordinary text.
                let titleKey = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                if narratedTitleKeys.insert(titleKey).inserted {
                    output.append(emittedDocumentTitle ? title : "# \(title)")
                    emittedDocumentTitle = true
                }
            }
            let tableRects = page.tables.map(\.bounds)
            for paragraph in page.paragraphs where !tableRects.contains(where: { containsCenter(paragraph.bounds, in: $0) }) {
                output.append(paragraph.text)
            }
            for table in page.tables {
                output.append(tableAnnouncement(
                    pageIndex: pageIndex,
                    rowCount: table.rowCount,
                    columnCount: table.columnCount
                ))
            }
        }
        return output.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func containsCenter(_ rect: CGRect, in normalized: PDFNormalizedRect) -> Bool {
        CGRect(x: normalized.x, y: normalized.y, width: normalized.width, height: normalized.height)
            .contains(CGPoint(x: rect.midX, y: rect.midY))
    }

    private static func cleaned(_ value: String?) -> String? {
        value?
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Whether a page's or form's resources hold an image XObject, looking into forms up to three deep.
private func resourcesDrawPicture(_ owner: CGPDFDictionaryRef, depth: Int) -> Bool {
    var resources: CGPDFDictionaryRef?
    var xObjects: CGPDFDictionaryRef?
    guard CGPDFDictionaryGetDictionary(owner, "Resources", &resources), let resources,
          CGPDFDictionaryGetDictionary(resources, "XObject", &xObjects), let xObjects
    else { return false }
    var found = false
    CGPDFDictionaryApplyBlock(xObjects, { _, object, _ in
        var stream: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
              let streamDictionary = CGPDFStreamGetDictionary(stream)
        else { return true }
        var subtype: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(streamDictionary, "Subtype", &subtype), let subtype else { return true }
        switch String(cString: subtype) {
        case "Image": found = true
        case "Form" where depth < 3: found = resourcesDrawPicture(streamDictionary, depth: depth + 1)
        default: break
        }
        return !found
    }, nil)
    return found
}
