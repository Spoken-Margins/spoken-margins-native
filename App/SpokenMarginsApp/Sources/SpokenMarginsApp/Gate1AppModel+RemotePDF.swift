import Foundation
import SessionKit
import SessionKitSharing

/// What a paper page's add turned into (#7201).
enum PaperPageImport {
    case paper(itemId: String, outcome: ImportOutcome)
    case page(BrowserTextHandoff)
}

/// The items just added as a paper's page without its paper, until their banner says it. Noted where the page's text is
/// in hand, so the banner never reads the item back on the main thread.
@MainActor
enum PageOnlyPaperAdds {
    private static var itemIds: Set<String> = []

    static func note(_ itemId: String, text: String) {
        if PaperPagePDF.isPageOnly(text) { itemIds.insert(itemId) }
    }

    static func take(_ itemId: String) -> Bool { itemIds.remove(itemId) != nil }
}

/// The named PDF is no longer than the page: a summary sheet, or the page already has the whole article.
private struct PaperPagePDFNotThePaper: Error {}

/// Web PDFs: a PDF shared from Safari or the share sheet, and a PDF link typed or pasted into Link or Podcast whose
/// address has no .pdf ending, such as arXiv's `/pdf/<id>` (#758). The resolver spots those by their `%PDF-` header.
extension Gate1AppModel {
    /// Imports the PDF a pasted or typed link serves. It never changes Now Playing, and its banner offers the next step as
    /// every other add's does (#5876); a link list's PDF joins its collection instead (#3769, `reportAddedToLibrary`).
    @discardableResult
    func importPDFFromLinkField(_ url: URL) async throws -> (itemId: String, title: String) {
        var outcome = ImportOutcome.added
        let itemId = try await importRemotePDFInBackground(url: url, onboardingSteps: [.addedOwnSource], onOutcome: { outcome = $0 })
        // The rows were reloaded by the import, so the new item's title is there.
        let title = libraryItems.first { $0.id == itemId }?.title ?? "the PDF"
        reportAddedToLibrary(title: title, itemId: itemId, alreadyHere: outcome == .alreadyHere)
        return (itemId, title)
    }

    @discardableResult
    func importRemotePDFInBackground(
        url: URL,
        onboardingSteps: Set<OnboardingStep> = [.addedOwnSource, .addedFromSafari],
        fallbackTitle: String? = nil,
        bibliography: @escaping @Sendable (PDFBibliography?) -> PDFBibliography? = { $0 },
        onOutcome: ((ImportOutcome) -> Void)? = nil
    ) async throws -> String {
        #if canImport(PDFKit)
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
            throw SourceFileImportError.remotePDFInvalidResponse
        }
        return try await importDownloadedPDF(
            data, sourceURL: url, fallbackTitle: fallbackTitle, onboardingSteps: onboardingSteps, bibliography: bibliography,
            onOutcome: onOutcome
        )
        #else
        throw SourceFileImportError.pdfImportUnavailable
        #endif
    }

    /// #7201: a paper's page usually gives only its abstract and names the open PDF. The listener's own add of such a
    /// page asks for that PDF, with no cookies and no sign-in, and saves the paper with the page as its source. When
    /// the PDF can't be read the page is saved, saying so where it ends.
    /// `onlyTextSHA256`: for a friend's packet, the sender's text. The PDF is taken only when it is that text, so their
    /// Margins never move onto a document they were not recorded on.
    func paperInstead(of handoff: BrowserTextHandoff, onlyTextSHA256: String? = nil) async -> PaperPageImport {
        guard let address = PaperPagePDF.candidate(for: handoff), let page = URL(string: handoff.source.url) else {
            return .page(handoff)
        }
        do {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            let session = URLSession(configuration: configuration)
            defer { session.finishTasksAndInvalidate() }
            var request = URLRequest(url: address)
            request.timeoutInterval = 30
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
                throw SourceFileImportError.remotePDFInvalidResponse
            }
            var outcome = ImportOutcome.added
            let pageText = handoff.text
            let itemId = try await importDownloadedPDF(
                data, sourceURL: page, title: handoff.source.title, paperPDF: address.absoluteString, onboardingSteps: [.addedOwnSource],
                accepts: Self.paperCheck(pageText: pageText, senderSHA256: onlyTextSHA256),
                onOutcome: { outcome = $0 })
            diagnostics["lastPaperPagePDF"] = "paper"
            return .paper(itemId: itemId, outcome: outcome)
        } catch is PaperPagePDFNotThePaper {
            diagnostics["lastPaperPagePDF"] = "page_is_as_long"
            return .page(handoff)
        } catch {
            diagnostics["lastPaperPagePDF"] = "unreadable:\(SafeErrorText.describe(error))"
            return .page(PaperPagePDF.pageOnly(handoff))
        }
    }

    /// Whether a named PDF is the page's paper. Runs where the PDF is read, off the main thread.
    nonisolated static func paperCheck(pageText: String, senderSHA256: String?) -> @Sendable (String) -> Bool {
        { pdfText in
            PaperPagePDF.isThePaper(pdfText: pdfText, pageText: pageText)
                && (senderSHA256 == nil || PortableArticleAnchorResolver.normalizedContentSHA256(pdfText) == senderSHA256)
        }
    }

    /// A PDF's bytes, already fetched: checked to be a PDF (a login page is refused), extracted off the main thread, and
    /// added as an item. `bibliography` may fill the citation the extractor found (#4341: a paper source's metadata
    /// fills it when the PDF names no DOI). `fallbackTitle` names the item when the PDF has no title of its own, in
    /// place of the address's last part.
    @discardableResult
    func importDownloadedPDF(
        _ data: Data,
        sourceURL url: URL,
        fallbackTitle: String? = nil,
        title: String? = nil,
        paperPDF: String? = nil, // set when `url` is the paper's web page and not the file (#7201)
        onboardingSteps: Set<OnboardingStep> = [.addedOwnSource, .addedFromSafari],
        bibliography: @escaping @Sendable (PDFBibliography?) -> PDFBibliography? = { $0 },
        accepts: @escaping @Sendable (String) -> Bool = { _ in true },
        onOutcome: ((ImportOutcome) -> Void)? = nil
    ) async throws -> String {
        #if canImport(PDFKit)
        let pdfHeader = Data("%PDF-".utf8)
        guard data.prefix(1_024).range(of: pdfHeader) != nil else {
            throw SourceFileImportError.remotePDFInvalidResponse
        }
        guard data.count <= 50 * 1_024 * 1_024 else {
            throw SourceFileImportError.remotePDFTooLarge
        }
        let (extracted, accepted) = try await Task.detached(priority: .userInitiated) {
            let extracted = try NativePDFDocumentExtractor.extractStructured(from: data)
            return (extracted, accepts(extracted.document.text))
        }.value
        guard accepted else { throw PaperPagePDFNotThePaper() }
        var documentStructure = extracted.documentStructure
        documentStructure.bibliography = bibliography(documentStructure.bibliography)
        let decodedName = url.deletingPathExtension().lastPathComponent.removingPercentEncoding
            ?? url.deletingPathExtension().lastPathComponent
        let fileTitle = decodedName.trimmingCharacters(in: .whitespacesAndNewlines)
        let handoff = BrowserTextHandoff(
            captureMode: .markdownFile,
            source: BrowserTextSource(
                url: url.absoluteString,
                title: title ?? extracted.title ?? fallbackTitle ?? (fileTitle.isEmpty ? "Shared PDF" : fileTitle)
            ),
            text: extracted.document.text,
            contentFormat: .plainText,
            documentStructure: documentStructure,
            paperPDF: paperPDF
        )
        let itemId = try await importBrowserTextInBackgroundOffMain(
            handoff, structuredDocument: extracted.document, onOutcome: onOutcome)
        await keepOriginalPDF(data, itemId: itemId) // #4338: a PDF imported again replaces its item's copy (#556)
        await savePDFClips(extracted.clips, itemId: itemId, cutFrom: extracted.document)
        diagnostics["lastRemotePDFImport"] = url.absoluteString
        markOnboardingSteps(onboardingSteps)
        return itemId
        #else
        throw SourceFileImportError.pdfImportUnavailable
        #endif
    }

    /// A PDF the share sheet saved to the app group (#828 returns the new item for the pending-share message).
    /// `webAddress`: the page a Safari toolbar PDF came from (#6520), recorded as the source as the link route did.
    func importLocalSharedPDFInBackground(
        url: URL, webAddress: String? = nil, onOutcome: ((ImportOutcome) -> Void)? = nil
    ) async throws -> String {
        #if canImport(PDFKit)
        let (extracted, sourceSHA256) = try await Task.detached(priority: .userInitiated) {
            // The file is hashed a chunk at a time and read by PDFKit from disk; its bytes are never held (#4338).
            let hash = try? SourceCatalogVerifier.sha256(ofFileAt: url)
            return (try NativePDFDocumentExtractor.extractStructured(fromFile: url, sourceSHA256: hash), hash)
        }.value
        let fileTitle = url.deletingPathExtension().lastPathComponent
        // Meet's long file names become short titles, as the share card says (#2998).
        let title = MeetingDocTitle.shortTitle(forFileName: url.lastPathComponent)
            ?? extracted.title ?? (fileTitle.isEmpty ? "Shared PDF" : fileTitle)
        let handoff = BrowserTextHandoff(
            captureMode: .markdownFile,
            source: BrowserTextSource(
                url: ToolbarPDFHandoff.recordedSourceAddress(fileURL: url, webAddress: webAddress),
                title: title
            ),
            text: extracted.document.text,
            contentFormat: .plainText,
            documentStructure: extracted.documentStructure
        )
        let itemId = try await importBrowserTextInBackgroundOffMain(
            handoff, structuredDocument: extracted.document, onOutcome: onOutcome)
        await keepOriginalPDF(copying: url, itemId: itemId, expectedSHA256: sourceSHA256) // #4338
        await savePDFClips(extracted.clips, itemId: itemId, cutFrom: extracted.document)
        diagnostics["lastSharedPDFImport"] = url.lastPathComponent
        markOnboardingSteps([.addedOwnSource, .addedFromSafari])
        return itemId
        #else
        throw SourceFileImportError.pdfImportUnavailable
        #endif
    }

    /// The import a PDF takes: a PDF imported again moves its Margins to the new text in the background (#556).
    @discardableResult
    func importBrowserTextInBackgroundOffMain(
        _ handoff: BrowserTextHandoff, structuredDocument: StructuredDocument?, onOutcome: ((ImportOutcome) -> Void)? = nil
    ) async throws -> String {
        let (item, outcome) = try await browserTextImportEngine().importBrowserTextInBackgroundOffMainWithOutcome(
            Self.sanitizedBrowserTextHandoff(handoff), structuredDocument: structuredDocument
        )
        onOutcome?(outcome)
        if let store, let support = try? applicationSupportDirectory() {
            let ledger = requireOfflineLedger(store: store, rootDirectory: support)
            await ledger.removeRetiredPreparedAudio(itemId: item.id)
        }
        if item.mediaType == "pdf" { PreparedSpeechHooks.texts.invalidate(itemId: item.id) }
        try await reloadLibraryRowsOffMain(store: try requireStore()) // the rows are on screen when this returns, as before (#2505)
        return recordBackgroundBrowserTextImport(item, handoff: handoff)
    }

    /// `importBrowserTextInBackground`, and whether the text was already in the Library word for word (#5523, #5876).
    func importBrowserTextInBackgroundWithOutcome(_ handoff: BrowserTextHandoff) throws -> (itemId: String, outcome: ImportOutcome) {
        let imported = try browserTextImportEngine().importBrowserTextInBackgroundWithOutcome(Self.sanitizedBrowserTextHandoff(handoff))
        return (try finishBackgroundBrowserTextImport(imported.item, handoff: handoff), imported.outcome)
    }

    func finishBackgroundBrowserTextImport(_ item: Item, handoff: BrowserTextHandoff) throws -> String {
        if item.mediaType == "pdf" { PreparedSpeechHooks.texts.invalidate(itemId: item.id) }
        libraryItems = try loadLibraryRows(store: try requireStore())
        return recordBackgroundBrowserTextImport(item, handoff: handoff)
    }

    /// `importBrowserTextInBackground` for a caller that is already in a `Task`: the new item is written as before, and
    /// the whole-Library read that follows runs off the main thread and is awaited, so the rows are on screen when this
    /// returns (what `reportAddedToLibrary` and `openItem` read next). The synchronous version stays for the callers
    /// that cannot await (#2256).
    @discardableResult
    func importBrowserTextInBackgroundReloadingOffMain(
        _ handoff: BrowserTextHandoff, structuredDocument: StructuredDocument? = nil, listenerAdded: Bool = true
    ) async throws -> String {
        let item = try browserTextImportEngine().importBrowserTextInBackground(
            Self.sanitizedBrowserTextHandoff(handoff), structuredDocument: structuredDocument, listenerAdded: listenerAdded)
        return try await finishBackgroundBrowserTextImportOffMain(item, handoff: handoff)
    }

    func finishBackgroundBrowserTextImportOffMain(_ item: Item, handoff: BrowserTextHandoff) async throws -> String {
        if item.mediaType == "pdf" { PreparedSpeechHooks.texts.invalidate(itemId: item.id) }
        try await reloadLibraryRowsOffMain(store: try requireStore())
        return recordBackgroundBrowserTextImport(item, handoff: handoff)
    }

    private func recordBackgroundBrowserTextImport(_ item: Item, handoff: BrowserTextHandoff) -> String {
        scheduleTextAudioPrewarmIfNeeded(itemId: item.id)
        diagnostics["lastBackgroundBrowserTextImport"] = item.id
        if let structure = item.documentStructure {
            recordPDFExtractionDiagnostics(structure)
        }
        markOnboardingSteps(onboardingSteps(for: handoff))
        return item.id
    }


    func recordPDFExtractionDiagnostics(_ structure: PDFDocumentStructure) {
        diagnostics["lastPDFExtractionEngine"] = structure.extractionEngine.rawValue
        diagnostics["lastPDFAnalysisStatus"] = structure.analysisStatus.rawValue
        diagnostics["lastPDFPageCount"] = "\(structure.pageCount)"
        diagnostics["lastPDFAnalyzedPageCount"] = "\(structure.analyzedPageCount)"
        diagnostics["lastPDFTableCount"] = "\(structure.tables.count)"
    }

    func onboardingSteps(for handoff: BrowserTextHandoff) -> Set<OnboardingStep> {
        switch handoff.captureMode {
        case .markdownFile, .plainTextFile:
            return [.addedOwnSource, .addedFromFiles]
        case .selectedText, .readablePage:
            return [.addedOwnSource, .addedFromSafari]
        }
    }
}
