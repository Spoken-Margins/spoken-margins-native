import Foundation
import UniformTypeIdentifiers
#if !SM_SHARE_EXTENSION
// The app's test target compiles this file too (#6531), so a test drives the share extension's own routing with real
// item providers and real files. There the shared types come from the app and SessionKit; the extension compiles them in.
import SessionKit
@testable import SpokenMarginsApp
#endif

/// Where a share's files and packets are written. The App Group in the share extension; a test's own folder in a test,
/// such as a read-only one standing in for a full phone (#6531).
struct ShareHandoffDestination: Sendable {
    var handoffs: @Sendable () throws -> SourceLinkHandoffStore
    var packages: @Sendable () throws -> SpokenMarginsPackageHandoffStore

    static let appGroup = ShareHandoffDestination(
        handoffs: { try SourceLinkHandoffStore.appGroup() },
        packages: { try SpokenMarginsPackageHandoffStore.appGroup() }
    )

    /// Every hand-off folder under one root, as the App Group lays them out.
    static func folder(_ root: URL) -> ShareHandoffDestination {
        ShareHandoffDestination(
            handoffs: { SourceLinkHandoffStore(baseDirectory: root) },
            packages: { SpokenMarginsPackageHandoffStore(baseDirectory: root) }
        )
    }
}

/// The share extension's routing (#6531): which representation of a share becomes which hand-off, the file reads and
/// copies, and which failure the listener reads. `SourceLinkShareViewController` only shows the result and writes it.
/// Foundation-only, so the app's tests compile this same file and run it with real `NSItemProvider`s and real files.
struct ShareSheetRouting: Sendable {
    var destination: ShareHandoffDestination = .appGroup
    /// Whether this share's plain `http` and subscription links may still be made https (#6756).
    var makesSecure: @Sendable () -> Bool = { true }

    struct ProviderCandidate: @unchecked Sendable {
        let provider: NSItemProvider
        let identifier: String
    }

    struct BrowserTextSharePayload: Codable, Sendable {
        struct Source: Codable, Sendable {
            var url: String
            var title: String
            var author: String?
            var publishedAt: String?
        }

        struct Continuation: Codable, Sendable {
            var startSession = false
            var preferredPlaybackOwner = "app"
        }

        var id: String
        /// Set for shared text, so each share is its own Library item (#662).
        var itemId: String?
        var schemaVersion = "browser-text-handoff.v1"
        var captureMode: String
        var contentFormat: String
        var source: Source
        var text: String
        var requestedContinuation = Continuation()
        var createdAt = ISO8601DateFormatter().string(from: Date())
        /// The page's own cut mark from the preprocessor (#7148): "opening" is "cut" or "whole".
        var metadata: [String: String]?
    }

    enum SharedImport: Sendable {
        /// A web link, as its https address and, for one shared as plain `http`, what to remember of that (#6533).
        case sourceLink(SecureWebLink)
        case remotePDF(SecureWebLink)
        /// A PDF copied into the App Group. `sourceAddress` is the https address of the page the share sheet read it in
        /// (#6559), kept as the item's source like the toolbar's (#6520); nil for a file from Files or another app.
        case localPDF(String, sourceAddress: String?)
        case browserText(BrowserTextSharePayload)
        /// Plain text another app shared, such as a ChatGPT response (#662). Used only when
        /// nothing else in the share yields a file, PDF, page or link.
        case sharedText(BrowserTextSharePayload)
        case spokenMarginsPackage
        /// A meeting transcript file (`.vtt`, `.srt`, `.docx`), copied into the App Group unread with the name it was
        /// shared under; the app imports it (#2997).
        case transcriptFile(name: String)
        /// An MP3, M4A or M4B file, copied into the App Group unread under the name it was shared with; the app imports it
        /// through the same import as a pick from Files (#5683).
        case audioFile(name: String)
        /// A Google Docs document link (#2998): tried once as a Word export on this share, ahead of the page's text
        /// (Docs draws its pages on a canvas, so the text is worthless). The original link string is kept for the handoff.
        case googleDoc(GoogleDocLink, link: String)

        /// A link the app would download again, rather than content the share carried.
        var isLink: Bool {
            switch self {
            case .sourceLink, .remotePDF: true
            case .localPDF, .browserText, .sharedText, .spokenMarginsPackage, .transcriptFile, .audioFile, .googleDoc: false
            }
        }
    }

    /// Walks a share's attachments and reports the first hand-off one yields, or why none did. `trace` records what
    /// each tried representation yielded, for the share diagnostics (#5338). Completes once, on the main queue.
    func route(
        _ providers: [NSItemProvider],
        trace: CandidateTrace = CandidateTrace(),
        completion: @escaping @Sendable (Result<SharedImport, Error>) -> Void
    ) {
        guard !providers.isEmpty else {
            completion(.failure(SourceLinkShareError.noInput))
            return
        }
        // Safari's PDF viewer offers the PDF it is showing as well as its URL.
        // The PDF comes first: a re-download of the link can return an HTML
        // page instead (#271). The file is only copied here, never parsed.
        // Ordinary webpages still prefer the readable-page property list, and
        // links wait until every other representation has been tried.
        let candidates = ShareSheetRepresentationOrder.candidates(
            from: providers,
            conforms: { $0.hasItemConformingToTypeIdentifier($1) },
            additionalIdentifiers: { provider, preferredIdentifiers in
                provider.registeredTypeIdentifiers.filter {
                    !preferredIdentifiers.contains($0)
                        && self.acceptsRegisteredIdentifier($0, suggestedName: provider.suggestedName)
                }
            }
        ).map { ProviderCandidate(provider: $0.provider, identifier: $0.identifier) }
        // Plain text another app shared goes after everything, links included (#662), so a link
        // written in a share's text never replaces the share's own public.url.
        let isSharedText = { (candidate: ProviderCandidate) in
            SharedTextIntake.isPlainText(candidate.identifier)
                && !SharedTextIntake.namesTextFile(candidate.provider.suggestedName)
        }
        let ordered = candidates.filter { !isSharedText($0) } + candidates.filter(isSharedText)
        // The walk is shared with the app's tests (#1049): it hands off the first content any candidate
        // yields, a link only once no file, PDF or page result is left to try (#271), and shared text
        // only once nothing else is left (#662).
        // A file that is refused or can't be copied doesn't end the walk (#6446, #6477, #6562): a PDF over the size limit,
        // a text file too large or unreadable, or a copy that failed. A web PDF's link or another representation still
        // wins. Why each attempt failed is kept, and said only when nothing else was found.
        let failures = ShareFailureLog()
        // Once Safari's own page came back empty, a plain http address for it isn't fetched instead (#6756).
        var narrowed = self
        narrowed.makesSecure = { !failures.failures.contains { $0 is EmptySafariPage } }
        let walk = narrowed
        ShareSheetCandidateWalk.run(
            ordered,
            identifier: \.identifier,
            load: { (candidate: ProviderCandidate, report: @escaping CandidateReport) in
                walk.loadCandidate(candidate, detail: { trace.note(detail: $0, for: candidate.identifier) }) { outcome in
                    trace.record(outcome, for: candidate.identifier)
                    report(outcome.keepingFailure(failures.carriesOn(after:)))
                }
            },
            resume: { next in DispatchQueue.main.async(execute: next) },
            completion: { (result: Result<SharedImport, Error>?) in
                guard let result else {
                    if let refusal = failures.refusal {
                        completion(.failure(refusal))
                        return
                    }
                    let identifiers = Array(Set(ordered.map(\.identifier))).sorted().joined(separator: ", ")
                    completion(.failure(SourceLinkShareError.unsupportedInput(identifiers)))
                    return
                }
                completion(result)
            }
        )
    }

    typealias CandidateReport = @Sendable (ShareSheetCandidateOutcome<SharedImport>) -> Void
    typealias CandidateDetail = @Sendable (String) -> Void

    /// The candidates the walk tried and what each yielded, in order (#5338). Loads report on any queue, one at a time.
    final class CandidateTrace: @unchecked Sendable {
        private let lock = NSLock()
        private var details: [String: String] = [:]
        private var tried: [ShareExtensionShareRecord.Candidate] = []

        func note(detail: String, for identifier: String) {
            lock.lock(); defer { lock.unlock() }
            details[identifier] = detail
        }

        func record(_ outcome: ShareSheetCandidateOutcome<SharedImport>, for identifier: String) {
            let name: String
            switch outcome {
            case .content: name = "content"
            case .link: name = "link"
            case .sharedText: name = "shared_text"
            case .nothing: name = "nothing"
            case .failed: name = "failed"
            }
            lock.lock(); defer { lock.unlock() }
            tried.append(.init(type: identifier, outcome: name, detail: details.removeValue(forKey: identifier)))
        }

        var candidates: [ShareExtensionShareRecord.Candidate] {
            lock.lock(); defer { lock.unlock() }
            return tried
        }
    }

    /// Loads one candidate and reports what it yielded, once.
    private func loadCandidate(
        _ candidate: ProviderCandidate,
        detail: @escaping CandidateDetail,
        report: @escaping CandidateReport
    ) {
        let candidateType = UTType(candidate.identifier)
        if isSpokenMarginsPackage(candidate) {
            candidate.provider.loadFileRepresentation(forTypeIdentifier: candidate.identifier) { url, error in
                guard let url else {
                    let name = candidate.provider.suggestedName
                    report(.failed(ShareAttemptFailure.handOver(error, kind: .packet, fileName: name)
                        ?? ShareAttemptFailure(kind: .packet, reason: .providerGaveNothing, fileName: name)))
                    return
                }
                do {
                    _ = try destination.packages().savePackage(
                        from: url,
                        suggestedFilename: candidate.provider.suggestedName
                    )
                    report(.content(.spokenMarginsPackage))
                } catch let refusal as SpokenMarginsPackageHandoffStoreError {
                    report(.failed(refusal))
                } catch {
                    // The copy itself failed: a full disk says so (#6562).
                    report(.failed(copyFailure(error, kind: .packet, fileName: candidate.provider.suggestedName)))
                }
            }
            return
        }
        if candidateType?.conforms(to: .pdf) == true {
            candidate.provider.loadFileRepresentation(forTypeIdentifier: candidate.identifier) { url, error in
                if let url {
                    // Over the share's limit (#6446): kept by the walk, which still tries a link; never "could not read this share".
                    if let tooLarge = pdfTooLarge(fileURL: url, suggestedName: candidate.provider.suggestedName) {
                        report(.failed(tooLarge))
                    } else {
                        // A file that exists but couldn't be copied is kept with its reason (#6562). Loading the same
                        // bytes into the extension's memory won't help, so the walk goes on to the next
                        // representation, such as the URL.
                        report(persistedPDFCopy(from: url, suggestedName: candidate.provider.suggestedName).outcome)
                    }
                } else {
                    loadCandidateItem(
                        candidate,
                        instead: ShareAttemptFailure.handOver(error, kind: .pdf, fileName: candidate.provider.suggestedName),
                        detail: detail, report: report)
                }
            }
            return
        }
        // An audio file is copied as it is, never decoded here: the app imports it (#5683). Matched by its type or by the
        // name the share gave it, so an MP3 a share registers only as generic data still goes.
        if isAudioCandidate(candidate) {
            candidate.provider.loadFileRepresentation(forTypeIdentifier: candidate.identifier) { url, error in
                if let url {
                    report(audioOutcome(copying: url, candidate: candidate))
                } else {
                    loadCandidateItem(
                        candidate,
                        instead: ShareAttemptFailure.handOver(error, kind: .audio, fileName: candidate.provider.suggestedName),
                        detail: detail, report: report)
                }
            }
            return
        }
        // A meeting transcript file is copied as it is, never read here: the app parses it. A `.vtt`, `.srt` or `.docx`
        // is named by the share, whatever type it is registered as (#2997).
        if let name = transcriptFileName(of: candidate) {
            candidate.provider.loadFileRepresentation(forTypeIdentifier: candidate.identifier) { url, error in
                if let url {
                    report(transcriptOutcome(copying: url, name: name))
                } else {
                    loadCandidateItem(
                        candidate,
                        instead: ShareAttemptFailure.handOver(error, kind: .transcript, fileName: candidate.provider.suggestedName),
                        detail: detail, report: report)
                }
            }
            return
        }
        // A named Markdown or text file is read as a file. Plain text with no file name is loaded
        // as a string below, so its title comes from its first words, not a temporary file name.
        if candidateType?.conforms(to: .text) == true, SharedTextIntake.namesTextFile(candidate.provider.suggestedName) {
            candidate.provider.loadFileRepresentation(forTypeIdentifier: candidate.identifier) { url, error in
                do {
                    if let url,
                       let payload = try browserPayloadFromFile(
                           url,
                           identifier: candidate.identifier,
                           suggestedName: candidate.provider.suggestedName
                       ) {
                        report(.content(.browserText(payload)))
                    } else {
                        let failure = url == nil
                            ? ShareAttemptFailure.handOver(error, kind: .textFile, fileName: candidate.provider.suggestedName)
                            : nil
                        loadCandidateItem(candidate, instead: failure, detail: detail, report: report)
                    }
                } catch {
                    // A text file that is empty, too large, unreadable or in an encoding the decoder won't read (#6457,
                    // #6562): kept by the walk, which says so only if nothing else in the share is usable (#6477).
                    report(.failed(error))
                }
            }
            return
        }
        loadCandidateItem(candidate, detail: detail, report: report)
    }

    /// The file representation gave no file, so the item is tried. If that yields nothing either, `failure` says why
    /// the file never came (#6562).
    private func loadCandidateItem(
        _ candidate: ProviderCandidate,
        instead failure: ShareAttemptFailure?,
        detail: @escaping CandidateDetail,
        report: @escaping CandidateReport
    ) {
        loadCandidateItem(candidate, detail: detail) { outcome in
            if case .nothing = outcome, let failure {
                report(.failed(failure))
            } else {
                report(outcome)
            }
        }
    }

    private func loadCandidateItem(
        _ candidate: ProviderCandidate,
        detail: @escaping CandidateDetail,
        report: @escaping CandidateReport
    ) {
        candidate.provider.loadItem(forTypeIdentifier: candidate.identifier, options: nil) { item, loadError in
            // Whether Safari's preprocessor results arrived at all, and with page text (#5338).
            if candidate.identifier == UTType.propertyList.identifier {
                detail(pagePropertyListDetail(item, loadError: loadError as NSError?))
            }
            // A file the provider hands over by address (`public.file-url`): a transcript is copied, not read (#2997).
            if let url = SourceLinkShareRepresentation.url(from: item), url.isFileURL,
               let name = transcriptFileName(suggestedName: candidate.provider.suggestedName, fileURL: url) {
                report(transcriptOutcome(copying: url, name: name))
                return
            }
            // An audio file the provider hands over by address (`public.file-url`, or an audio type that loads as a URL).
            if let url = SourceLinkShareRepresentation.url(from: item), url.isFileURL,
               SharedAudioHandoffFolder.fileName(
                   suggestedName: candidate.provider.suggestedName, providerFileURL: url,
                   fallbackExtension: audioExtension(of: candidate.identifier)) != nil {
                report(audioOutcome(copying: url, candidate: candidate))
                return
            }
            let presentsPDF = candidate.provider.hasItemConformingToTypeIdentifier(UTType.pdf.identifier)
            // A PDF file or PDF bytes over the share's limit are refused here (#6446), before any path below would load the
            // whole file into the extension's memory. The walk keeps the refusal and still tries a link.
            if let tooLarge = pdfTooLarge(
                item: item,
                isPDFCandidate: UTType(candidate.identifier)?.conforms(to: .pdf) == true,
                suggestedName: candidate.provider.suggestedName
            ) {
                report(.failed(tooLarge))
                return
            }
            // A PDF representation that loads as a web URL would send the link again (#271),
            // so for those only a file or bytes count; otherwise try the data representation.
            // The link is kept as the last fallback, after the data and every other attachment.
            let isPDFCandidate = UTType(candidate.identifier)?.conforms(to: .pdf) == true
            let pdfFallbackLink = isPDFCandidate
                ? SourceLinkShareRepresentation.pdfFallbackLink(from: item).flatMap(webURL).flatMap { sharedURLImport($0, forcePDF: true) }
                : nil
            // A PDF file or bytes are copied here, so a failed copy keeps its reason (#6562). A PDF file under another
            // representation (`public.file-url`) is copied under its own name, as before.
            let itemFileURL = SourceLinkShareRepresentation.url(from: item).flatMap { $0.isFileURL ? $0 : nil }
            let pdfCopy: PDFCopy
            if isPDFCandidate {
                pdfCopy = sharedPDFCopy(from: item, suggestedName: candidate.provider.suggestedName)
            } else if let itemFileURL, itemFileURL.pathExtension.lowercased() == "pdf" {
                pdfCopy = persistedPDFCopy(from: itemFileURL)
            } else {
                pdfCopy = .notPDF
            }
            let sharedImport: SharedImport?
            if isPDFCandidate || pdfCopy.isPDF {
                sharedImport = pdfCopy.sharedImport
            } else {
                do {
                    sharedImport = try self.sharedImport(
                        from: item,
                        identifier: candidate.identifier,
                        presentsPDF: presentsPDF,
                        suggestedName: candidate.provider.suggestedName
                    )
                } catch {
                    // A text file by address that is too large or in an encoding the decoder won't read (#6477): kept by
                    // the walk, which still tries the share's other attachments and says this sentence only if none is usable.
                    report(.failed(error))
                    return
                }
            }
            if let sharedImport, case .sharedText = sharedImport {
                // A file, PDF, page or link elsewhere in the share wins over its text (#662).
                report(.sharedText(sharedImport))
            } else if let sharedImport {
                report(sharedImport.isLink ? .link(sharedImport) : .content(sharedImport))
            } else if presentsPDF {
                candidate.provider.loadDataRepresentation(forTypeIdentifier: candidate.identifier) { data, _ in
                    if let data, pdfFallbackLink == nil,
                       let tooLarge = pdfTooLarge(item: data, isPDFCandidate: isPDFCandidate, suggestedName: candidate.provider.suggestedName) {
                        // No web link to fall back to: refused, kept by the walk, which says the size sentence only if
                        // nothing else in the share is found (#6446).
                        report(.failed(tooLarge))
                        return
                    }
                    let dataCopy = data.map { persistedPDFCopy(from: $0, suggestedName: candidate.provider.suggestedName) } ?? .notPDF
                    if let sharedImport = dataCopy.sharedImport {
                        report(.content(sharedImport))
                    } else if let pdfFallbackLink {
                        report(.link(pdfFallbackLink))
                    } else if let failure = dataCopy.failure ?? pdfCopy.failure {
                        // Kept by the walk with its reason (#6562).
                        report(.failed(failure))
                    } else {
                        report(.nothing)
                    }
                }
            } else if let failure = pdfCopy.failure {
                report(.failed(failure))
            } else {
                report(.nothing)
            }
        }
    }

    private func sharedImport(
        from item: Any?,
        identifier: String,
        presentsPDF: Bool,
        suggestedName: String? = nil
    ) throws -> SharedImport? {
        if identifier == UTType.propertyList.identifier,
           var results = browserResultsFromPropertyList(item) {
            // The preprocessor sends the open PDF's bytes when it can (#271). Take them out
            // first, so the link search below never scans megabytes of base64.
            let pagePDF = SourceLinkShareRepresentation.pagePDF(fromPageResults: results)
            results.removeValue(forKey: SourceLinkShareRepresentation.pagePDFKey)
            // A Google Doc open in Safari takes the Doc path before its page text (#2998).
            if let url = firstHTTPSURL(in: results), let doc = GoogleDocLink.parse(url.absoluteString) {
                return .googleDoc(doc, link: url.absoluteString)
            }
            if browserResultsDescribePDF(results) {
                // The page's own address goes with its bytes, so the item keeps its link and is found again (#6559).
                if let pagePDF,
                   let persisted = persistedPDFImport(
                       from: pagePDF.data,
                       suggestedName: pagePDF.suggestedFilename,
                       sourceAddress: ToolbarPDFHandoff.pageSourceAddress(fromPageResults: results)
                   ) {
                    return persisted
                }
                if let url = firstHTTPSURL(in: results), let link = SecureWebLink(url) {
                    return .remotePDF(link)
                }
            }
            if let payload = browserPayload(fromResults: results) {
                return .browserText(payload)
            }
            if let url = firstHTTPSURL(in: results) {
                return sharedURLImport(
                    url,
                    forcePDF: presentsPDF || browserResultsDescribePDF(results)
                )
            }
            // Safari's results arrived and there is nothing in them. Without the results key they never arrived, and the
            // link beside them is fetched as before (#5338).
            if deliversPageResults(item) {
                // A PDF whose bytes didn't come is not an empty page: its http address goes, made secure.
                if browserResultsDescribePDF(results),
                   let url = ["url", "documentURL"].compactMap({ results[$0] as? String })
                    .compactMap({ URL(string: $0) }).compactMap({ webURL($0) }).first,
                   let link = sharedURLImport(url, forcePDF: true) {
                    return link
                }
                throw EmptySafariPage()
            }
        }
        if let url = SourceLinkShareRepresentation.url(from: item) {
            if url.isFileURL {
                if url.pathExtension.lowercased() == "pdf" {
                    return persistedPDFImport(from: url)
                }
                // A text file the decoder refuses throws its `PlainTextFileRefusal`, as on the named-file route (#6477).
                return try browserPayloadFromFile(url, identifier: identifier).map(SharedImport.browserText)
            }
            return webURL(url).flatMap { sharedURLImport($0, forcePDF: presentsPDF) }
        }
        if let data = item as? Data, presentsPDF,
           let persisted = persistedPDFImport(from: data, suggestedName: suggestedName) {
            return persisted
        }
        if let data = item as? Data,
           let text = String(data: data, encoding: .utf8),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return sharedTextImport(text.trimmingCharacters(in: .whitespacesAndNewlines), identifier: identifier, presentsPDF: presentsPDF)
        }
        if let dictionary = item as? [String: Any] ?? item as? NSDictionary as? [String: Any],
           let url = firstWebURL(in: dictionary) {
            return sharedURLImport(url, forcePDF: presentsPDF)
        }
        if let text = item as? String {
            return sharedTextImport(text.trimmingCharacters(in: .whitespacesAndNewlines), identifier: identifier, presentsPDF: presentsPDF)
        }
        return nil
    }

    /// A string shared as text (#662): a link, alone or with a short note around it ("Title" then the link), goes as that
    /// link, as Paste & go decides (#4809), whatever type the share calls the string. Anything else becomes a text item
    /// holding the whole text, but only for the plain-text types.
    private func sharedTextImport(_ text: String, identifier: String, presentsPDF: Bool) -> SharedImport? {
        let route = SharedTextIntake.route(text)
        if case .link(let url) = route {
            return sharedURLImport(url, forcePDF: presentsPDF)
        }
        // A link with no space before it ("Listen:https://…") isn't a word of its own to the classifier; the detector finds it.
        // One link only: two are the listener's text, and a subscription link in text must be alone (#6533).
        if let url = soleURL(in: text), text.count < url.absoluteString.count + 20 {
            return sharedURLImport(url, forcePDF: presentsPDF)
        }
        switch route {
        case .link:
            return nil // handled above
        case .text(let title, let body):
            guard SharedTextIntake.isPlainText(identifier) else { return nil }
            return .sharedText(BrowserTextSharePayload(
                id: "browser-text-\(UUID().uuidString)",
                itemId: SharedTextIntake.newItemID(),
                captureMode: "plain_text_file",
                contentFormat: "markdown",
                source: .init(url: SharedTextIntake.sourceURL, title: title),
                text: body
            ))
        case nil:
            return nil
        }
    }

    /// The name a share gave a meeting transcript file, when the candidate is one to copy: a typed representation of a
    /// file the share names `.vtt`, `.srt` or `.docx`. The address representations are read as items instead (below).
    private func transcriptFileName(of candidate: ProviderCandidate) -> String? {
        let addressIdentifiers = [
            ShareSheetRepresentationOrder.fileURLIdentifier,
            ShareSheetRepresentationOrder.urlIdentifier,
            ShareSheetRepresentationOrder.propertyListIdentifier
        ]
        guard !addressIdentifiers.contains(candidate.identifier) else { return nil }
        return TranscriptHandoffFolder.isTranscriptFile(named: candidate.provider.suggestedName) ? candidate.provider.suggestedName : nil
    }

    /// The same, for a file address: the share's own name for it, else the file's.
    private func transcriptFileName(suggestedName: String?, fileURL: URL) -> String? {
        if TranscriptHandoffFolder.isTranscriptFile(named: suggestedName) { return suggestedName }
        return TranscriptHandoffFolder.isTranscriptFile(named: fileURL.lastPathComponent) ? fileURL.lastPathComponent : nil
    }

    /// Copies a transcript file into the App Group. A failure is reported with its reason (over 10 MB, a full disk, a
    /// failed copy), which the walk keeps while it goes on (#6562): another representation of the same file may still
    /// copy (a typed one after an address), and the sentence is said only if nothing else is found.
    private func transcriptOutcome(copying url: URL, name: String) -> ShareSheetCandidateOutcome<SharedImport> {
        do {
            let folder = TranscriptHandoffFolder(baseDirectory: try destination.handoffs().rootDirectory)
            try folder.save(from: url, originalName: name)
            return .content(.transcriptFile(name: name))
        } catch let message as TranscriptImportMessage where message.kind == .tooLarge {
            return .failed(message)
        } catch let message as TranscriptImportMessage where message.kind == .unsupportedType {
            // Not a transcript after all: not a failure, the next representation tries.
            return .nothing
        } catch let failure as ShareAttemptFailure {
            return .failed(failure)
        } catch {
            return .failed(copyFailure(error, kind: .transcript, fileName: name))
        }
    }

    /// Whether a candidate is an audio file to copy: an audio type, or any typed representation of a file the share names
    /// `.mp3`, `.m4a`, `.m4b` or `.mp4`. The address representations are read as items instead (`loadCandidateItem`).
    private func isAudioCandidate(_ candidate: ProviderCandidate) -> Bool {
        let addressIdentifiers = [
            ShareSheetRepresentationOrder.fileURLIdentifier,
            ShareSheetRepresentationOrder.urlIdentifier,
            ShareSheetRepresentationOrder.propertyListIdentifier
        ]
        guard !addressIdentifiers.contains(candidate.identifier) else { return false }
        if UTType(candidate.identifier)?.conforms(to: .audio) == true { return true }
        return SharedAudioHandoffFolder.isAudioFile(named: candidate.provider.suggestedName)
    }

    /// The file extension a type identifier names (`public.mp3` is `mp3`), for a share whose name has none.
    private func audioExtension(of identifier: String) -> String? {
        UTType(identifier)?.preferredFilenameExtension
    }

    /// Copies an audio file into the App Group under the name the share gave it. Anything that isn't one of the app's audio
    /// files (a `.wav`, say) lets the next representation try. A file that can't be copied is reported with its reason
    /// (a full disk, an empty file, a failed copy), which the walk keeps while the next representation tries (#6562).
    /// Also the several-file share's audio copy (#6406), in the controller.
    func audioOutcome(copying url: URL, candidate: ProviderCandidate) -> ShareSheetCandidateOutcome<SharedImport> {
        guard let name = SharedAudioHandoffFolder.fileName(
            suggestedName: candidate.provider.suggestedName, providerFileURL: url,
            fallbackExtension: audioExtension(of: candidate.identifier)
        ) else { return .nothing }
        do {
            let folder = SharedAudioHandoffFolder(baseDirectory: try destination.handoffs().rootDirectory)
            try folder.save(from: url, fileName: name)
            return .content(.audioFile(name: name))
        } catch SharedAudioHandoffFolder.SaveError.unsupportedType {
            return .nothing
        } catch SharedAudioHandoffFolder.SaveError.emptyFile {
            return .failed(TranscriptImportMessage(.empty, fileName: name))
        } catch SharedAudioHandoffFolder.SaveError.noSpace {
            return .failed(ShareAttemptFailure(kind: .audio, reason: .noSpace, fileName: name))
        } catch {
            return .failed(copyFailure(error, kind: .audio, fileName: name))
        }
    }

    private static let sharedFileAddressPrefix = "shared-file://share-sheet/"

    /// Why a shared text file's hand-off couldn't be written (#6562): the text file's copy into the App Group, so a full
    /// disk is said under the file's name, not the hand-off's. Text from a page or another app keeps its own error.
    static func textHandoffFailure(_ error: Error, payload: BrowserTextSharePayload) -> Error {
        let address = payload.source.url
        guard address.hasPrefix(sharedFileAddressPrefix) else { return error }
        let encoded = String(address.dropFirst(sharedFileAddressPrefix.count))
        return copyFailure(error, kind: .textFile, fileName: encoded.removingPercentEncoding)
    }

    private func copyFailure(_ error: Error, kind: ShareAttemptFailure.Kind, fileName: String?) -> ShareAttemptFailure {
        Self.copyFailure(error, kind: kind, fileName: fileName)
    }

    /// A failed copy with its reason (#6562). An App Group that can't be opened is no fault of the file, so it gets the
    /// generic failure line rather than "try sharing it again".
    private static func copyFailure(_ error: Error, kind: ShareAttemptFailure.Kind, fileName: String?) -> ShareAttemptFailure {
        if let storeError = error as? SourceLinkHandoffStoreError, case .appGroupUnavailable = storeError {
            return ShareAttemptFailure(kind: kind, reason: .appGroupUnavailable, fileName: fileName)
        }
        return ShareAttemptFailure.copy(error, kind: kind, fileName: fileName)
    }

    /// A PDF representation's item: a copied file or bytes, never a link.
    private func sharedPDFCopy(from item: Any?, suggestedName: String?) -> PDFCopy {
        if let url = SourceLinkShareRepresentation.url(from: item), url.isFileURL {
            return persistedPDFCopy(from: url, suggestedName: suggestedName)
        }
        if let data = item as? Data {
            return persistedPDFCopy(from: data, suggestedName: suggestedName)
        }
        return .notPDF
    }

    /// A web link as its hand-off, made https (#6533). Nil for an address that isn't a web link, and for one that isn't
    /// https once this share's page came back empty (#6756).
    private func sharedURLImport(_ url: URL, forcePDF: Bool = false) -> SharedImport? {
        guard let link = SecureWebLink(url), makesSecure() || url.scheme?.lowercased() == "https" else { return nil }
        let address = link.url.absoluteString
        if !forcePDF, let doc = GoogleDocLink.parse(address) { return .googleDoc(doc, link: address) }
        return forcePDF || link.url.pathExtension.lowercased() == "pdf" ? .remotePDF(link) : .sourceLink(link)
    }

    /// A shared PDF over `SharedPDFTooLarge.maximumBytes`, as a file address or as bytes (#6446). Nil for anything else.
    private func pdfTooLarge(item: Any?, isPDFCandidate: Bool, suggestedName: String?) -> SharedPDFTooLarge? {
        if let url = SourceLinkShareRepresentation.url(from: item), url.isFileURL {
            guard isPDFCandidate || url.pathExtension.lowercased() == "pdf" else { return nil }
            return pdfTooLarge(fileURL: url, suggestedName: suggestedName)
        }
        guard let data = item as? Data, isPDFCandidate || SourceLinkShareRepresentation.isPDFData(data) else { return nil }
        return SharedPDFTooLarge.refusal(byteCount: data.count, fileName: suggestedName)
    }

    /// The size check alone, read from the file's attributes, so the file is never loaded to measure it.
    private func pdfTooLarge(fileURL url: URL, suggestedName: String?) -> SharedPDFTooLarge? {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }
        let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        return SharedPDFTooLarge.refusal(byteCount: size, fileName: suggestedName ?? url.lastPathComponent)
    }

    /// A shared PDF's copy into the App Group: the import, why the copy failed (#6562), or not a PDF at all.
    private enum PDFCopy: Sendable {
        case copied(SharedImport)
        case failed(ShareAttemptFailure)
        case notPDF

        var sharedImport: SharedImport? {
            guard case .copied(let sharedImport) = self else { return nil }
            return sharedImport
        }

        var failure: ShareAttemptFailure? {
            guard case .failed(let failure) = self else { return nil }
            return failure
        }

        var isPDF: Bool {
            guard case .notPDF = self else { return true }
            return false
        }

        /// As one candidate's outcome: a failure is reported for the walk to keep.
        var outcome: ShareSheetCandidateOutcome<SharedImport> {
            switch self {
            case .copied(let sharedImport): return .content(sharedImport)
            case .failed(let failure): return .failed(failure)
            case .notPDF: return .nothing
            }
        }
    }

    private func persistedPDFCopy(from url: URL, suggestedName: String? = nil) -> PDFCopy {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let copiedURL = try destination.handoffs().savePDF(from: url, suggestedFilename: suggestedName)
            return .copied(.localPDF(copiedURL.absoluteString, sourceAddress: nil))
        } catch {
            return .failed(copyFailure(error, kind: .pdf, fileName: suggestedName ?? url.lastPathComponent))
        }
    }

    private func persistedPDFCopy(
        from data: Data,
        suggestedName: String? = nil,
        sourceAddress: String? = nil
    ) -> PDFCopy {
        // Bytes that aren't a PDF aren't one to copy; that refusal comes before any write.
        guard SourceLinkShareRepresentation.isPDFData(data) else { return .notPDF }
        do {
            let copiedURL = try destination.handoffs().savePDF(data: data, suggestedFilename: suggestedName)
            return .copied(.localPDF(copiedURL.absoluteString, sourceAddress: sourceAddress))
        } catch {
            return .failed(copyFailure(error, kind: .pdf, fileName: suggestedName))
        }
    }

    private func persistedPDFImport(from url: URL, suggestedName: String? = nil) -> SharedImport? {
        persistedPDFCopy(from: url, suggestedName: suggestedName).sharedImport
    }

    private func persistedPDFImport(
        from data: Data,
        suggestedName: String? = nil,
        sourceAddress: String? = nil
    ) -> SharedImport? {
        persistedPDFCopy(from: data, suggestedName: suggestedName, sourceAddress: sourceAddress).sharedImport
    }

    private func browserPayloadFromFile(
        _ url: URL,
        identifier: String,
        suggestedName: String? = nil
    ) throws -> BrowserTextSharePayload? {
        let fileExtension = url.pathExtension.lowercased()
        let declaredType = UTType(identifier)
        let isPDF = fileExtension == "pdf" || declaredType?.conforms(to: .pdf) == true
        guard isPDF || ["md", "markdown", "txt"].contains(fileExtension) || declaredType?.conforms(to: .text) == true else { return nil }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }
        guard !isPDF else { return nil }
        // The one plain-text decoder (#6457). The extension's 10 MB cap is checked before the file is read into its
        // memory; a file over it, or one the decoder won't read, ends the share with its own sentence.
        let shownName = suggestedName ?? url.lastPathComponent
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > PlainTextFileDecoding.shareExtensionMaximumBytes {
            throw PlainTextFileRefusal(.tooLargeToShare(megabytes: PlainTextFileDecoding.shareExtensionMaximumBytes / 1_000_000), fileName: shownName)
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ShareAttemptFailure.copy(error, kind: .textFile, fileName: shownName)
        }
        guard let text = PlainTextFileDecoding.decode(data) else { throw PlainTextFileRefusal(.unreadable, fileName: shownName) }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TranscriptImportMessage(.empty, fileName: shownName)
        }
        let isMarkdown = fileExtension == "md" || fileExtension == "markdown"
        let sourceFileName = suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? suggestedName!
            : url.lastPathComponent
        let sourceTitle = (sourceFileName as NSString).deletingPathExtension
        let encodedFileName = sourceFileName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "shared-file"
        return BrowserTextSharePayload(
            id: "browser-text-\(UUID().uuidString)",
            captureMode: isMarkdown ? "markdown_file" : "plain_text_file",
            contentFormat: isMarkdown ? "markdown" : "plain_text",
            source: .init(
                url: "\(Self.sharedFileAddressPrefix)\(encodedFileName)",
                title: sourceTitle.isEmpty ? "Shared File" : sourceTitle
            ),
            text: text
        )
    }

    private func browserPayload(fromResults results: [String: Any]) -> BrowserTextSharePayload? {
        let markdown = (results["markdown"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fallbackText = (results["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let content = markdown.isEmpty ? fallbackText : markdown
        guard !content.isEmpty else { return nil }
        let contentFormat = markdown.isEmpty ? "plain_text" : "markdown"
        let sourceURL = ["canonicalURL", "url", "documentURL"]
            .compactMap { results[$0] as? String }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? "about:blank"
        let title = (results["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return BrowserTextSharePayload(
            id: "browser-text-\(UUID().uuidString)",
            captureMode: "readable_page",
            contentFormat: contentFormat,
            source: .init(
                url: sourceURL,
                title: title?.isEmpty == false ? title! : "Shared Web Page",
                author: results["author"] as? String,
                publishedAt: results["publishedAt"] as? String
            ),
            text: content,
            metadata: (results["opening"] as? String).map { ["opening": $0] }
        )
    }

    /// Safari's page property list as a diagnostic word (#5338): whether the preprocessor's results arrived, and
    /// whether they carried page text.
    /// `no_item` means the representation didn't load at all.
    /// When nothing arrived, the load's error domain and code (never its text) say why: Safari couldn't turn the
    /// preprocessor's result into a property list, say (#5338).
    private func pagePropertyListDetail(_ item: Any?, loadError: NSError?) -> String {
        guard let item else {
            return loadError.map { "no_item(\($0.domain):\($0.code))" } ?? "no_item"
        }
        guard let dictionary = item as? [String: Any] ?? item as? NSDictionary as? [String: Any] else { return "not_a_dictionary" }
        let rawResults = dictionary[NSExtensionJavaScriptPreprocessingResultsKey]
            ?? dictionary["NSExtensionJavaScriptPreprocessingResultsKey"]
        guard let results = rawResults as? [String: Any] ?? rawResults as? NSDictionary as? [String: Any] else {
            return "results_missing"
        }
        return browserPayload(fromResults: results) == nil ? "no_text" : "text"
    }

    private func deliversPageResults(_ item: Any?) -> Bool {
        guard let dictionary = item as? [String: Any] ?? item as? NSDictionary as? [String: Any] else { return false }
        let results = dictionary[NSExtensionJavaScriptPreprocessingResultsKey]
            ?? dictionary["NSExtensionJavaScriptPreprocessingResultsKey"]
        return (results as? [String: Any] ?? results as? NSDictionary as? [String: Any]) != nil
    }

    private func browserResultsFromPropertyList(_ item: Any?) -> [String: Any]? {
        guard let dictionary = item as? [String: Any] ?? item as? NSDictionary as? [String: Any] else { return nil }
        let rawResults = dictionary[NSExtensionJavaScriptPreprocessingResultsKey]
            ?? dictionary["NSExtensionJavaScriptPreprocessingResultsKey"]
            ?? dictionary
        return rawResults as? [String: Any] ?? rawResults as? NSDictionary as? [String: Any]
    }

    private func browserResultsDescribePDF(_ results: [String: Any]) -> Bool {
        if (results["isPDFDocument"] as? Bool) == true { return true }
        if let contentType = results["contentType"] as? String,
           contentType.lowercased().split(separator: ";", maxSplits: 1).first == "application/pdf" {
            return true
        }
        return ["canonicalURL", "url", "documentURL"]
            .compactMap { results[$0] as? String }
            .compactMap(URL.init(string:))
            .contains { $0.pathExtension.lowercased() == "pdf" }
    }

    private func acceptsRegisteredIdentifier(_ identifier: String, suggestedName: String?) -> Bool {
        if identifier == SpokenMarginsPackageHandoffStore.uniformTypeIdentifier
            || ((suggestedName ?? "") as NSString).pathExtension.lowercased() == SpokenMarginsPackageHandoffStore.fileExtension {
            return true
        }
        // A transcript file is accepted by its name: `.vtt` and `.srt` are text types, which the check below would pass
        // over unless the share names a text file (#2997).
        if TranscriptHandoffFolder.isTranscriptFile(named: suggestedName) { return true }
        guard let type = UTType(identifier), type.conforms(to: .text) else { return true }
        return SharedTextIntake.acceptsTextRepresentation(identifier: identifier, suggestedName: suggestedName)
    }

    private func isSpokenMarginsPackage(_ candidate: ProviderCandidate) -> Bool {
        candidate.identifier == SpokenMarginsPackageHandoffStore.uniformTypeIdentifier
            || ((candidate.provider.suggestedName ?? "") as NSString).pathExtension.lowercased()
                == SpokenMarginsPackageHandoffStore.fileExtension
    }

    /// The one link in `text`, when there is only one and it isn't a subscription link.
    private func soleURL(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard detector?.numberOfMatches(in: text, options: [], range: range) == 1,
              let url = firstURL(in: text), !SecureWebLink.isSubscription(url.absoluteString) else { return nil }
        return url
    }

    private func firstURL(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = detector?.matches(in: text, options: [], range: range).first(where: { $0.url != nil }),
              let url = match.url, let written = Range(match.range, in: text) else { return nil }
        // The detector makes a bare "example.com" or "README.md" an http link: only one the text writes out counts.
        if url.scheme?.lowercased() == "http", !text[written].lowercased().hasPrefix("http://") { return nil }
        return webURL(url)
    }

    /// The first link anywhere in `value` that is https, or that may be made so.
    private func firstWebURL(in value: Any) -> URL? {
        if let url = value as? URL {
            return webURL(url)
        }
        if let text = value as? String {
            return firstURL(in: text)
        }
        if let dictionary = value as? [String: Any] {
            let preferredKeys = ["url", "URL", "shareURL", "episodeURL", "canonicalURL", "link"]
            for key in preferredKeys {
                if let nested = dictionary[key], let url = firstWebURL(in: nested) {
                    return url
                }
            }
            for nested in dictionary.values {
                if let url = firstWebURL(in: nested) {
                    return url
                }
            }
        }
        if let array = value as? [Any] {
            for nested in array {
                if let url = firstWebURL(in: nested) {
                    return url
                }
            }
        }
        return nil
    }

    /// Safari's page results stay https-only: an `http` page's own address isn't fetched in place of what Safari read.
    private func firstHTTPSURL(in value: Any) -> URL? {
        var httpsOnly = self
        httpsOnly.makesSecure = { false }
        return httpsOnly.firstWebURL(in: value)
    }

    /// The address as shared, when the app can open it: https, or one `SecureWebLink` makes https.
    private func webURL(_ url: URL) -> URL? {
        if url.scheme?.lowercased() == "https" { return url }
        return makesSecure() && SecureWebLink(url) != nil ? url : nil
    }
}

enum SourceLinkShareError: Error, LocalizedError {
    case noInput
    case unsupportedInput(String = "")

    var errorDescription: String? {
        switch self {
        case .noInput:
            return "No shared input was provided."
        case .unsupportedInput(let identifiers):
            let representationNote = identifiers.isEmpty ? "" : " The share offered: \(identifiers)."
            return "Spoken Margins could not read this share, so nothing was added. Share a .spokenmargins session, web page, podcast link, PDF, text, a Markdown or text file, a meeting transcript (.vtt, .srt or .docx), or an audio file (.mp3, .m4a or .m4b). Or copy the text and use Paste & go.\(representationNote)"
        }
    }
}
