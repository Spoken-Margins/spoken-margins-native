import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class SourceLinkShareViewController: UIViewController, @unchecked Sendable {
    private struct ProviderCandidate: @unchecked Sendable {
        let provider: NSItemProvider
        let identifier: String
    }

    private struct BrowserTextSharePayload: Codable, Sendable {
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
    }

    /// What one attachment says about itself, for `SharedFileShare`, without loading anything.
    nonisolated private static func shareAttachment(_ provider: NSItemProvider) -> SharedFileShare.Attachment {
        let identifiers = provider.registeredTypeIdentifiers
        return SharedFileShare.Attachment(
            suggestedName: provider.suggestedName,
            typeExtensions: identifiers.compactMap { UTType($0)?.preferredFilenameExtension },
            isAudioType: identifiers.contains { UTType($0)?.conforms(to: .audio) == true },
            hasFileData: identifiers.contains { identifier in
                guard let type = UTType(identifier) else { return false }
                return type.conforms(to: .data) && !type.conforms(to: .url) && !type.conforms(to: .propertyList)
            })
    }

    /// The type to load an attachment's file by: the one whose extension the file name ends in, else the first that is
    /// data (never a link or an address).
    nonisolated private static func fileIdentifier(of provider: NSItemProvider, fileExtension: String?) -> String? {
        let identifiers = provider.registeredTypeIdentifiers
        if let fileExtension, let match = identifiers.first(where: { UTType($0)?.preferredFilenameExtension?.lowercased() == fileExtension }) {
            return match
        }
        return identifiers.first { identifier in
            guard let type = UTType(identifier) else { return false }
            return type.conforms(to: .data) && !type.conforms(to: .url) && !type.conforms(to: .propertyList)
        }
    }

    /// What a several-file share sent.
    private struct SeveralFilesReport: Sendable {
        var batchId: String?
        var sent = 0
        /// The documents counted in `sent`, which reach the app only if the batch commits.
        var batchedNames: [String] = []
        var failedNames: [String] = []
        var others = 0
        var routes: [ShareExtensionShareRecord.Candidate] = []
    }

    /// Hands off each file of a several-file share, one after another (#6406): documents into one batch the app imports
    /// as a several-file pick, audio and packets each to the folder they go to when shared alone. Every file is copied by
    /// the file system, never read into the extension's memory. A class with a `step` method, not a nested recursive
    /// function, for the Release optimizer crash `ShareSheetCandidateWalk` notes (#1453).
    private final class SeveralFilesHandOff: @unchecked Sendable {
        private let providers: [NSItemProvider]
        private let attachments: [SharedFileShare.Attachment]
        private let completion: @Sendable (SeveralFilesReport) -> Void
        private let batch: SharedFileBatchFolder.Writer?
        private var report = SeveralFilesReport()

        init(providers: [NSItemProvider], attachments: [SharedFileShare.Attachment], completion: @escaping @Sendable (SeveralFilesReport) -> Void) {
            self.providers = providers
            self.attachments = attachments
            self.completion = completion
            batch = (try? SourceLinkHandoffStore.appGroup().rootDirectory).map { SharedFileBatchFolder(baseDirectory: $0).begin() }
        }

        func start() { step(0) }

        private func step(_ index: Int) {
            guard index < providers.count else { finish(); return }
            let provider = providers[index]
            let next: @Sendable () -> Void = { DispatchQueue.main.async { self.step(index + 1) } }
            switch SharedFileShare.kind(of: attachments[index], index: index) {
            case .other:
                report.others += 1
                note("other", "skipped")
                step(index + 1)
            case .document(let fileName):
                let fileExtension = (fileName as NSString).pathExtension.lowercased()
                guard let batch, let identifier = SourceLinkShareViewController.fileIdentifier(of: provider, fileExtension: fileExtension) else {
                    fail(fileName, route: "document"); step(index + 1); return
                }
                provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                    // The provider's file lasts only for this call, so the copy happens here.
                    let copied = url.map { (try? batch.add(from: $0, fileName: fileName)) != nil } ?? false
                    DispatchQueue.main.async {
                        if copied {
                            self.report.batchedNames.append(fileName)
                            self.sent("document")
                        } else {
                            self.fail(fileName, route: "document")
                        }
                        next()
                    }
                }
            case .audio:
                let name = provider.suggestedName ?? "Audio file \(index + 1)"
                guard let identifier = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .audio) == true })
                    ?? SourceLinkShareViewController.fileIdentifier(of: provider, fileExtension: nil) else {
                    fail(name, route: "audio"); step(index + 1); return
                }
                let candidate = ProviderCandidate(provider: provider, identifier: identifier)
                provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                    let copied: Bool
                    if let url, case .content = SourceLinkShareViewController.audioOutcome(copying: url, candidate: candidate) {
                        copied = true
                    } else {
                        copied = false
                    }
                    DispatchQueue.main.async {
                        if copied { self.sent("audio") } else { self.fail(name, route: "audio") }
                        next()
                    }
                }
            case .packet:
                let name = provider.suggestedName ?? "Shared session \(index + 1)"
                let identifier = provider.registeredTypeIdentifiers.contains(SpokenMarginsPackageHandoffStore.uniformTypeIdentifier)
                    ? SpokenMarginsPackageHandoffStore.uniformTypeIdentifier
                    : SourceLinkShareViewController.fileIdentifier(of: provider, fileExtension: SpokenMarginsPackageHandoffStore.fileExtension)
                guard let identifier else { fail(name, route: "packet"); step(index + 1); return }
                let suggestedName = provider.suggestedName
                provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                    let copied = url.map {
                        (try? SpokenMarginsPackageHandoffStore.appGroup().savePackage(from: $0, suggestedFilename: suggestedName)) != nil
                    } ?? false
                    DispatchQueue.main.async {
                        if copied { self.sent("packet") } else { self.fail(name, route: "packet") }
                        next()
                    }
                }
            }
        }

        private func sent(_ route: String) {
            report.sent += 1
            note(route, "content")
        }

        private func fail(_ name: String, route: String) {
            report.failedNames.append(SharedFileShare.shownName(name))
            note(route, "failed")
        }

        /// Routes and outcomes only, never names, for the share diagnostics (#5338).
        private func note(_ route: String, _ outcome: String) {
            report.routes.append(.init(type: route, outcome: outcome))
        }

        private func finish() {
            report.batchId = (try? batch?.commit()) ?? nil
            // Copied documents reach the app only in a committed batch: if the commit failed (a full disk, say), they
            // were not sent, and the card names them.
            if report.batchId == nil, !report.batchedNames.isEmpty {
                report.sent -= report.batchedNames.count
                report.failedNames.append(contentsOf: report.batchedNames.map(SharedFileShare.shownName))
                note("document", "failed_commit")
            }
            completion(report)
        }
    }

    private func handleSeveralFiles(_ report: SeveralFilesReport) {
        let record = ShareExtensionShareRecord(
            attachmentTypes: sharedAttachmentTypes,
            route: "several_files",
            candidates: report.routes,
            handoffId: report.batchId,
            errorCode: report.sent == 0 ? "nothing_sent" : (report.failedNames.isEmpty ? nil : "some_not_sent")
        )
        if let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SourceLinkHandoffStore.appGroupIdentifier
        ) {
            try? record.save(inAppGroupRoot: containerURL)
        }
        if let words = SharedFileShare.sentText(sent: report.sent, failedNames: report.failedNames, others: report.others) {
            showSaved(words)
        } else {
            showError(SharedFileShare.nothingSentText)
        }
    }

    private enum SharedImport: Sendable {
        case sourceLink(String)
        case remotePDF(String)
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

    private var didProcess = false
    /// Each attachment's registered types, for the share diagnostics (#271).
    private var sharedAttachmentTypes: [[String]] = []
    /// What each tried representation yielded, for the share diagnostics (#5338).
    private let candidateTrace = CandidateTrace()
    private var didCompleteRequest = false
    private typealias ExtractionCompletion = @Sendable (Result<SharedImport, Error>) -> Void
    private let cardView = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private let closeButton = UIButton(type: .system)
    /// The Google Doc export under way (#2998), held so Done or the 8 s ceiling can end it; it finishes only once.
    private var googleDocTask: Task<Void, Never>?
    private var googleDocFinished = false
    private var stepsHost: UIViewController?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        preferredContentSize = CGSize(width: 320, height: 148)
        configureStatusUI()
        updateStatus("Adding to your library…")
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Swiped away while a Doc opens: the link handoff stays for the app, as Done keeps it (#2998).
        googleDocFinished = true
        googleDocTask?.cancel()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !didProcess else { return }
        didProcess = true
        // Several files shared at once (#6406): every one goes, not just the first the walk below would pick.
        let providers = extensionContext?.inputItems
            .compactMap { $0 as? NSExtensionItem }
            .flatMap { $0.attachments ?? [] } ?? []
        let attachments = providers.map(Self.shareAttachment)
        if SharedFileShare.isSeveralFiles(attachments) {
            sharedAttachmentTypes = providers.map(\.registeredTypeIdentifiers)
            SeveralFilesHandOff(providers: providers, attachments: attachments) { [weak self] report in
                DispatchQueue.main.async { self?.handleSeveralFiles(report) }
            }.start()
            return
        }
        extractSharedImport { [weak self] result in
            DispatchQueue.main.async {
                self?.handle(result)
            }
        }
    }

    private func extractSharedImport(completion: @escaping ExtractionCompletion) {
        let providers = extensionContext?.inputItems
            .compactMap { $0 as? NSExtensionItem }
            .flatMap { $0.attachments ?? [] } ?? []
        sharedAttachmentTypes = providers.map(\.registeredTypeIdentifiers)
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
                        && Self.acceptsRegisteredIdentifier($0, suggestedName: provider.suggestedName)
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
        let trace = candidateTrace
        // A file that is refused or can't be copied doesn't end the walk (#6446, #6477, #6562): a PDF over the size limit,
        // a text file too large or unreadable, or a copy that failed. A web PDF's link or another representation still
        // wins. Why each attempt failed is kept, and said only when nothing else was found.
        let failures = ShareFailureLog()
        ShareSheetCandidateWalk.run(
            ordered,
            identifier: \.identifier,
            load: { (candidate: ProviderCandidate, report: @escaping CandidateReport) in
                Self.loadCandidate(candidate, detail: { trace.note(detail: $0, for: candidate.identifier) }) { outcome in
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

    private typealias CandidateReport = @Sendable (ShareSheetCandidateOutcome<SharedImport>) -> Void
    private typealias CandidateDetail = @Sendable (String) -> Void

    /// The candidates the walk tried and what each yielded, in order (#5338). Loads report on any queue, one at a time.
    private final class CandidateTrace: @unchecked Sendable {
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
    nonisolated private static func loadCandidate(
        _ candidate: ProviderCandidate,
        detail: @escaping CandidateDetail,
        report: @escaping CandidateReport
    ) {
        let candidateType = UTType(candidate.identifier)
        if isSpokenMarginsPackage(candidate) {
            candidate.provider.loadFileRepresentation(forTypeIdentifier: candidate.identifier) { url, _ in
                guard let url else {
                    report(.failed(ShareAttemptFailure(
                        kind: .packet, reason: .providerGaveNothing, fileName: candidate.provider.suggestedName)))
                    return
                }
                do {
                    _ = try SpokenMarginsPackageHandoffStore.appGroup().savePackage(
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
            candidate.provider.loadFileRepresentation(forTypeIdentifier: candidate.identifier) { url, _ in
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
                    loadCandidateItem(candidate, detail: detail, report: report)
                }
            }
            return
        }
        // An audio file is copied as it is, never decoded here: the app imports it (#5683). Matched by its type or by the
        // name the share gave it, so an MP3 a share registers only as generic data still goes.
        if isAudioCandidate(candidate) {
            candidate.provider.loadFileRepresentation(forTypeIdentifier: candidate.identifier) { url, _ in
                if let url {
                    report(audioOutcome(copying: url, candidate: candidate))
                } else {
                    loadCandidateItem(candidate, detail: detail, report: report)
                }
            }
            return
        }
        // A meeting transcript file is copied as it is, never read here: the app parses it. A `.vtt`, `.srt` or `.docx`
        // is named by the share, whatever type it is registered as (#2997).
        if let name = transcriptFileName(of: candidate) {
            candidate.provider.loadFileRepresentation(forTypeIdentifier: candidate.identifier) { url, _ in
                if let url {
                    report(transcriptOutcome(copying: url, name: name))
                } else {
                    loadCandidateItem(candidate, detail: detail, report: report)
                }
            }
            return
        }
        // A named Markdown or text file is read as a file. Plain text with no file name is loaded
        // as a string below, so its title comes from its first words, not a temporary file name.
        if candidateType?.conforms(to: .text) == true, SharedTextIntake.namesTextFile(candidate.provider.suggestedName) {
            candidate.provider.loadFileRepresentation(forTypeIdentifier: candidate.identifier) { url, _ in
                do {
                    if let url,
                       let payload = try browserPayloadFromFile(
                           url,
                           identifier: candidate.identifier,
                           suggestedName: candidate.provider.suggestedName
                       ) {
                        report(.content(.browserText(payload)))
                    } else {
                        loadCandidateItem(candidate, detail: detail, report: report)
                    }
                } catch {
                    // A text file too large or in an encoding the decoder won't read (#6457): kept by the walk, which says
                    // so only if nothing else in the share is usable (#6477).
                    report(.failed(error))
                }
            }
            return
        }
        loadCandidateItem(candidate, detail: detail, report: report)
    }

    nonisolated private static func loadCandidateItem(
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
                ? SourceLinkShareRepresentation.pdfFallbackLink(from: item).map { SharedImport.remotePDF($0.absoluteString) }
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
                    sharedImport = try Self.sharedImport(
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

    private func handle(_ result: Result<SharedImport, Error>) {
        var handoffId: String?
        var failure: Error?
        defer { recordShareDiagnostics(result, handoffId: handoffId, failure: failure) }
        do {
            switch result {
            case .success(.sourceLink(let inputURL)):
                let handoff = SourceLinkHandoff(
                    id: "source-link-\(UUID().uuidString)",
                    inputURL: inputURL,
                    sourceSurface: "share_sheet",
                    startSession: false
                )
                handoffId = try SourceLinkHandoffStore.appGroup().save(handoff)
                showSaved("Sent link to Spoken Margins.")
            case .success(.remotePDF(let inputURL)):
                let handoff = SourceLinkHandoff(
                    id: "source-link-\(UUID().uuidString)",
                    inputURL: inputURL,
                    sourceSurface: "share_sheet_pdf",
                    startSession: false
                )
                handoffId = try SourceLinkHandoffStore.appGroup().save(handoff)
                showSaved("Sent PDF to Spoken Margins.")
            case .success(.localPDF(let inputURL, let sourceAddress)):
                let handoff = SourceLinkHandoff(
                    id: "source-link-\(UUID().uuidString)",
                    inputURL: inputURL,
                    sourceSurface: "share_sheet_pdf_file",
                    startSession: false,
                    sourceAddress: sourceAddress
                )
                handoffId = try SourceLinkHandoffStore.appGroup().save(handoff)
                // A PDF saved from Google Docs under Meet's long name is called by its short title (#2998).
                let pdfName = URL(string: inputURL)?.lastPathComponent ?? ""
                if let short = MeetingDocTitle.shortTitle(forFileName: pdfName) {
                    showSaved("Sent \(TranscriptImportMessage.displayName(for: short)) to Spoken Margins.")
                } else {
                    showSaved("Sent PDF to Spoken Margins.")
                }
            case .success(.browserText(let payload)), .success(.sharedText(let payload)):
                try saveBrowserText(payload)
                handoffId = payload.id
                showSaved("Sent \(payload.source.title) to Spoken Margins.")
            case .success(.spokenMarginsPackage):
                showSaved("Sent shared session to Spoken Margins. Open Spoken Margins to import it.")
            case .success(.transcriptFile(let name)):
                showSaved("Sent \(Self.transcriptTitle(name)) to Spoken Margins.")
            case .success(.audioFile(let name)):
                showSaved("Sent \(Self.transcriptTitle(name)) to Spoken Margins.")
            case .success(.googleDoc(let link, let inputURL)):
                handoffId = try beginGoogleDoc(link, inputURL: inputURL)
            case .failure(let error):
                throw error
            }
        } catch {
            failure = error
            completeWithError(error)
        }
    }

    /// Writes what the share offered, what each tried representation yielded, which route won and the handoff it
    /// wrote to the App Group, so a lane run (#271) and the app's Diagnostics (#5338) can tell where a share stopped.
    /// Type identifiers, random ids and error codes only: no URLs, titles or text. Best effort; a failure never
    /// affects the share.
    private func recordShareDiagnostics(_ result: Result<SharedImport, Error>, handoffId: String?, failure: Error?) {
        let route: String
        switch result {
        case .success(.sourceLink): route = "share_sheet"
        case .success(.remotePDF): route = "share_sheet_pdf"
        case .success(.localPDF): route = "share_sheet_pdf_file"
        case .success(.browserText): route = "browser_text"
        case .success(.sharedText): route = "shared_text"
        case .success(.spokenMarginsPackage): route = "spoken_margins_package"
        case .success(.transcriptFile): route = "transcript_file"
        case .success(.audioFile): route = "audio_file"
        case .success(.googleDoc): route = "google_doc"
        case .failure: route = "failed"
        }
        var failureError = failure
        if case .failure(let error) = result { failureError = error }
        let record = ShareExtensionShareRecord(
            attachmentTypes: sharedAttachmentTypes,
            route: route,
            candidates: candidateTrace.candidates,
            handoffId: handoffId,
            errorCode: failureError.map(ShareExtensionShareRecord.failureCode)
        )
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SourceLinkHandoffStore.appGroupIdentifier
        ) else { return }
        try? record.save(inAppGroupRoot: containerURL)
    }

    private func saveBrowserText(_ payload: BrowserTextSharePayload) throws {
        guard let containerURL = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: SourceLinkHandoffStore.appGroupIdentifier
        ) else {
            throw SourceLinkHandoffStoreError.appGroupUnavailable(SourceLinkHandoffStore.appGroupIdentifier)
        }
        let directory = containerURL.appendingPathComponent("BrowserTextHandoffs", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(payload.id).appendingPathExtension("json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(payload).write(to: url, options: [.atomic])
    }

    private func completeWithError(_ error: Error) {
        showError(ListenerErrorText.message(for: error))
    }

    private func configureStatusUI() {
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.backgroundColor = .secondarySystemBackground
        cardView.layer.cornerRadius = 18
        cardView.layer.cornerCurve = .continuous

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = UIImage(systemName: "waveform.and.mic")
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
        // The app's `green` token (`AppSemanticColorRGB.green`): the stock green is 2.0:1 on this card in light mode.
        // The extension doesn't link SessionKit, so the values are copied; a host test keeps them equal (#3737).
        iconView.tintColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.50, green: 0.84, blue: 0.62, alpha: 1)
                : UIColor(red: 0.13, green: 0.43, blue: 0.30, alpha: 1)
        }
        iconView.contentMode = .scaleAspectFit

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "Spoken Margins"
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        // Wraps at the largest text sizes instead of truncating (#1941).
        titleLabel.numberOfLines = 0
        titleLabel.textColor = .label
        titleLabel.accessibilityTraits.insert(.header)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        // The Safari share journey script reads the result here (#5522).
        statusLabel.accessibilityIdentifier = "shareExtension.status.label"
        statusLabel.textAlignment = .left
        statusLabel.numberOfLines = 0
        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.adjustsFontForContentSizeCategory = true
        // Full-strength label: the status is the only place the result appears, and the secondary grey is 3.3:1 here (#3737).
        statusLabel.textColor = .label

        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setTitle("Done", for: .normal)
        // The same green as the icon beside it: the default tint (system blue) is 3.6:1 on this card in light mode (#3739).
        closeButton.setTitleColor(iconView.tintColor, for: .normal)
        closeButton.titleLabel?.font = .preferredFont(forTextStyle: .body)
        closeButton.titleLabel?.adjustsFontForContentSizeCategory = true
        closeButton.addTarget(self, action: #selector(close), for: .touchUpInside)
        closeButton.isHidden = true

        view.addSubview(cardView)
        cardView.addSubview(iconView)
        cardView.addSubview(titleLabel)
        cardView.addSubview(statusLabel)
        cardView.addSubview(closeButton)
        NSLayoutConstraint.activate([
            cardView.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            cardView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            cardView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),

            iconView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 16),
            iconView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 16),
            iconView.widthAnchor.constraint(equalToConstant: 28),
            iconView.heightAnchor.constraint(equalToConstant: 28),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: closeButton.leadingAnchor, constant: -8),
            // Top-aligned with the icon and at least as tall, so one line stays centred on it and a wrapped title grows down.
            titleLabel.topAnchor.constraint(equalTo: iconView.topAnchor),
            titleLabel.heightAnchor.constraint(greaterThanOrEqualTo: iconView.heightAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            statusLabel.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -16),
            statusLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            statusLabel.bottomAnchor.constraint(lessThanOrEqualTo: cardView.bottomAnchor, constant: -14),

            closeButton.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -16),
            closeButton.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            // Done is the only way out after an error, so it gets a 44 pt hit area (#1918).
            closeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
            closeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
    }

    private func updateStatus(_ text: String) {
        statusLabel.text = text
        // The label changes in place, which VoiceOver doesn't speak by itself, and a saved share closes soon after.
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private func showError(_ message: String) {
        updateStatus(message)
        closeButton.isHidden = false
    }

    private func showSaved(_ message: String) {
        updateStatus(message)
        closeButton.isHidden = false
        // With VoiceOver or Switch Control on, stay until Done so the status can be heard and Done reached.
        guard ShareSheetSavedClosePolicy.closesAutomatically(
            voiceOverRunning: UIAccessibility.isVoiceOverRunning,
            switchControlRunning: UIAccessibility.isSwitchControlRunning
        ) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + ShareSheetSavedClosePolicy.closeDelay) { [weak self] in
            self?.close()
        }
    }

    @objc private func close() {
        // Done while a Doc opens keeps the link handoff, so the app fetches it when it next comes forward.
        googleDocFinished = true
        googleDocTask?.cancel()
        guard !didCompleteRequest else { return }
        didCompleteRequest = true
        extensionContext?.completeRequest(returningItems: nil)
    }

    // MARK: Google Docs (#2998)

    /// The longest the card waits for Google before it leaves the link for the app.
    nonisolated private static let googleDocCeiling: TimeInterval = 8

    /// Starts a Google Doc share. The link handoff is written first, so swiping the card away loses nothing; it is replaced
    /// by the Word file when the export arrives, and deleted when the copy steps show, so the app won't fetch it again.
    private func beginGoogleDoc(_ link: GoogleDocLink, inputURL: String) throws -> String {
        let store = try SourceLinkHandoffStore.appGroup()
        let handoffId = try store.save(SourceLinkHandoff(
            id: "source-link-\(UUID().uuidString)", inputURL: inputURL, sourceSurface: "share_sheet", startSession: false))
        updateStatus("Opening the Google Doc\u{2026}")
        closeButton.isHidden = false
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("GoogleDocExport-\(UUID().uuidString)")
        googleDocTask = Task { [weak self] in
            let result = await withTaskGroup(of: GoogleDocExportResult?.self) { group in
                group.addTask { await GoogleDocExportFetcher.fetch(link, into: folder, timeout: Self.googleDocCeiling) }
                group.addTask {
                    try? await Task.sleep(nanoseconds: UInt64(Self.googleDocCeiling * 1_000_000_000))
                    return nil
                }
                let first = await group.next() ?? nil
                group.cancelAll()
                return first
            }
            await MainActor.run { self?.finishGoogleDoc(result, handoffId: handoffId, store: store) }
            try? FileManager.default.removeItem(at: folder)
        }
        return handoffId
    }

    /// Ends a Google Doc share once: the Word file, the copy steps, or the link left for the app.
    private func finishGoogleDoc(_ result: GoogleDocExportResult?, handoffId: String, store: SourceLinkHandoffStore) {
        guard !googleDocFinished, !didCompleteRequest else { return }
        googleDocFinished = true
        switch result {
        case .file(let fileURL, let name):
            do {
                let folder = TranscriptHandoffFolder(baseDirectory: store.rootDirectory)
                try folder.save(from: fileURL, originalName: name)
                try? store.deletePayload(payloadID: handoffId)
                showSaved("Sent \(Self.transcriptTitle(name)) to Spoken Margins.")
            } catch let message as TranscriptImportMessage where message.kind == .tooLarge {
                try? store.deletePayload(payloadID: handoffId)
                showError(message.errorDescription ?? "")
            } catch {
                showSaved("Sent link to Spoken Margins.")
            }
        case .needsSignIn:
            try? store.deletePayload(payloadID: handoffId)
            showGoogleDocSteps()
        case .tooLarge:
            try? store.deletePayload(payloadID: handoffId)
            showError(TranscriptImportMessage(.tooLarge, fileName: "Google Doc").errorDescription ?? "")
        case .unavailable, .failed, nil:
            // Offline, Google busy, or no answer in 8 s: the app tries the link when it next comes forward.
            showSaved("Sent link to Spoken Margins.")
        }
    }

    /// The copy steps inside the card: the app's own view, hosted. There is no Open button (an extension can't open another
    /// app), so the first step reads "Open it, tap ⋯", and Done closes the card. It stays until Done, VoiceOver or not.
    private func showGoogleDocSteps() {
        updateStatus("This Doc opens only with your Google sign-in.")
        statusLabel.isHidden = true
        closeButton.isHidden = false
        preferredContentSize = CGSize(width: 320, height: 600)
        cardView.backgroundColor = GoogleDocStepsColor.uiColor(GoogleDocStepsPalette.bone)
        cardView.layer.borderWidth = traitCollection.userInterfaceStyle == .dark ? 0.75 : 0
        cardView.layer.borderColor = GoogleDocStepsColor.uiColor(GoogleDocStepsPalette.border)
            .resolvedColor(with: traitCollection).cgColor
        let host = UIHostingController(rootView: GoogleDocCopyStepsView(firstStepLabel: "Open it, tap \u{22EF}"))
        host.view.backgroundColor = cardView.backgroundColor
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        cardView.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: cardView.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: cardView.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 8),
            host.view.bottomAnchor.constraint(equalTo: cardView.bottomAnchor)
        ])
        host.didMove(toParent: self)
        stepsHost = host
        UIAccessibility.post(notification: .screenChanged, argument: host.view)
    }

    nonisolated private static func sharedImport(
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
            if let url = firstWebURL(in: results), let doc = GoogleDocLink.parse(url.absoluteString) {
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
                if let url = firstWebURL(in: results) {
                    return .remotePDF(url.absoluteString)
                }
            }
            if let payload = browserPayload(fromResults: results) {
                return .browserText(payload)
            }
            if let url = firstWebURL(in: results) {
                return sharedURLImport(
                    url,
                    forcePDF: presentsPDF || browserResultsDescribePDF(results)
                )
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
            return validatedWebURL(url).map { sharedURLImport($0, forcePDF: presentsPDF) }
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
    nonisolated private static func sharedTextImport(_ text: String, identifier: String, presentsPDF: Bool) -> SharedImport? {
        let route = SharedTextIntake.route(text)
        if case .link(let url) = route {
            return sharedURLImport(url, forcePDF: presentsPDF)
        }
        // A link with no space before it ("Listen:https://…") isn't a word of its own to the classifier; the detector finds it.
        if let url = firstURL(in: text), text.count < url.absoluteString.count + 20 {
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
    nonisolated private static func transcriptFileName(of candidate: ProviderCandidate) -> String? {
        let addressIdentifiers = [
            ShareSheetRepresentationOrder.fileURLIdentifier,
            ShareSheetRepresentationOrder.urlIdentifier,
            ShareSheetRepresentationOrder.propertyListIdentifier
        ]
        guard !addressIdentifiers.contains(candidate.identifier) else { return nil }
        return TranscriptHandoffFolder.isTranscriptFile(named: candidate.provider.suggestedName) ? candidate.provider.suggestedName : nil
    }

    /// The same, for a file address: the share's own name for it, else the file's.
    nonisolated private static func transcriptFileName(suggestedName: String?, fileURL: URL) -> String? {
        if TranscriptHandoffFolder.isTranscriptFile(named: suggestedName) { return suggestedName }
        return TranscriptHandoffFolder.isTranscriptFile(named: fileURL.lastPathComponent) ? fileURL.lastPathComponent : nil
    }

    /// Copies a transcript file into the App Group. A failure is reported with its reason (over 10 MB, a full disk, a
    /// failed copy), which the walk keeps while it goes on (#6562): another representation of the same file may still
    /// copy (a typed one after an address), and the sentence is said only if nothing else is found.
    nonisolated private static func transcriptOutcome(copying url: URL, name: String) -> ShareSheetCandidateOutcome<SharedImport> {
        do {
            let folder = TranscriptHandoffFolder(baseDirectory: try SourceLinkHandoffStore.appGroup().rootDirectory)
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
    nonisolated private static func isAudioCandidate(_ candidate: ProviderCandidate) -> Bool {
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
    nonisolated private static func audioExtension(of identifier: String) -> String? {
        UTType(identifier)?.preferredFilenameExtension
    }

    /// Copies an audio file into the App Group under the name the share gave it. Anything that isn't one of the app's audio
    /// files (a `.wav`, say) lets the next representation try. A file that can't be copied is reported with its reason
    /// (a full disk, an empty file, a failed copy), which the walk keeps while the next representation tries (#6562).
    nonisolated private static func audioOutcome(copying url: URL, candidate: ProviderCandidate) -> ShareSheetCandidateOutcome<SharedImport> {
        guard let name = SharedAudioHandoffFolder.fileName(
            suggestedName: candidate.provider.suggestedName, providerFileURL: url,
            fallbackExtension: audioExtension(of: candidate.identifier)
        ) else { return .nothing }
        do {
            let folder = SharedAudioHandoffFolder(baseDirectory: try SourceLinkHandoffStore.appGroup().rootDirectory)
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

    /// A failed copy with its reason (#6562). An App Group that can't be opened is no fault of the file, so it gets the
    /// generic failure line rather than "try sharing it again".
    nonisolated private static func copyFailure(_ error: Error, kind: ShareAttemptFailure.Kind, fileName: String?) -> ShareAttemptFailure {
        if let storeError = error as? SourceLinkHandoffStoreError, case .appGroupUnavailable = storeError {
            return ShareAttemptFailure(kind: kind, reason: .appGroupUnavailable, fileName: fileName)
        }
        return ShareAttemptFailure.copy(error, kind: kind, fileName: fileName)
    }

    /// What the status line calls the file: its name without the extension, as the app titles the item.
    private static func transcriptTitle(_ name: String) -> String {
        // Meet's long file names are called by their short title, as the app titles the item (#2998).
        if let short = MeetingDocTitle.shortTitle(forFileName: name) { return TranscriptImportMessage.displayName(for: short) }
        let stem = (name as NSString).deletingPathExtension
        return TranscriptImportMessage.displayName(for: stem.isEmpty ? name : stem)
    }

    /// A PDF representation's item: a copied file or bytes, never a link.
    nonisolated private static func sharedPDFCopy(from item: Any?, suggestedName: String?) -> PDFCopy {
        if let url = SourceLinkShareRepresentation.url(from: item), url.isFileURL {
            return persistedPDFCopy(from: url, suggestedName: suggestedName)
        }
        if let data = item as? Data {
            return persistedPDFCopy(from: data, suggestedName: suggestedName)
        }
        return .notPDF
    }

    nonisolated private static func sharedURLImport(_ url: URL, forcePDF: Bool = false) -> SharedImport {
        if !forcePDF, let doc = GoogleDocLink.parse(url.absoluteString) { return .googleDoc(doc, link: url.absoluteString) }
        return forcePDF || url.pathExtension.lowercased() == "pdf"
            ? .remotePDF(url.absoluteString)
            : .sourceLink(url.absoluteString)
    }

    /// A shared PDF over `SharedPDFTooLarge.maximumBytes`, as a file address or as bytes (#6446). Nil for anything else.
    nonisolated private static func pdfTooLarge(item: Any?, isPDFCandidate: Bool, suggestedName: String?) -> SharedPDFTooLarge? {
        if let url = SourceLinkShareRepresentation.url(from: item), url.isFileURL {
            guard isPDFCandidate || url.pathExtension.lowercased() == "pdf" else { return nil }
            return pdfTooLarge(fileURL: url, suggestedName: suggestedName)
        }
        guard let data = item as? Data, isPDFCandidate || SourceLinkShareRepresentation.isPDFData(data) else { return nil }
        return SharedPDFTooLarge.refusal(byteCount: data.count, fileName: suggestedName)
    }

    /// The size check alone, read from the file's attributes, so the file is never loaded to measure it.
    nonisolated private static func pdfTooLarge(fileURL url: URL, suggestedName: String?) -> SharedPDFTooLarge? {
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

    nonisolated private static func persistedPDFCopy(from url: URL, suggestedName: String? = nil) -> PDFCopy {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let copiedURL = try SourceLinkHandoffStore.appGroup().savePDF(from: url, suggestedFilename: suggestedName)
            return .copied(.localPDF(copiedURL.absoluteString, sourceAddress: nil))
        } catch {
            return .failed(copyFailure(error, kind: .pdf, fileName: suggestedName ?? url.lastPathComponent))
        }
    }

    nonisolated private static func persistedPDFCopy(
        from data: Data,
        suggestedName: String? = nil,
        sourceAddress: String? = nil
    ) -> PDFCopy {
        // Bytes that aren't a PDF aren't one to copy; that refusal comes before any write.
        guard SourceLinkShareRepresentation.isPDFData(data) else { return .notPDF }
        do {
            let copiedURL = try SourceLinkHandoffStore.appGroup().savePDF(data: data, suggestedFilename: suggestedName)
            return .copied(.localPDF(copiedURL.absoluteString, sourceAddress: sourceAddress))
        } catch {
            return .failed(copyFailure(error, kind: .pdf, fileName: suggestedName))
        }
    }

    nonisolated private static func persistedPDFImport(from url: URL, suggestedName: String? = nil) -> SharedImport? {
        persistedPDFCopy(from: url, suggestedName: suggestedName).sharedImport
    }

    nonisolated private static func persistedPDFImport(
        from data: Data,
        suggestedName: String? = nil,
        sourceAddress: String? = nil
    ) -> SharedImport? {
        persistedPDFCopy(from: data, suggestedName: suggestedName, sourceAddress: sourceAddress).sharedImport
    }

    nonisolated private static func browserPayloadFromFile(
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
        guard let data = try? Data(contentsOf: url) else { return nil }
        guard let text = PlainTextFileDecoding.decode(data) else { throw PlainTextFileRefusal(.unreadable, fileName: shownName) }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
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
                url: "shared-file://share-sheet/\(encodedFileName)",
                title: sourceTitle.isEmpty ? "Shared File" : sourceTitle
            ),
            text: text
        )
    }

    nonisolated private static func browserPayload(fromResults results: [String: Any]) -> BrowserTextSharePayload? {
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
            text: content
        )
    }

    /// Safari's page property list as a diagnostic word (#5338): whether the preprocessor's results arrived, and
    /// whether they carried page text.
    /// `no_item` means the representation didn't load at all.
    /// When nothing arrived, the load's error domain and code (never its text) say why: Safari couldn't turn the
    /// preprocessor's result into a property list, say (#5338).
    nonisolated private static func pagePropertyListDetail(_ item: Any?, loadError: NSError?) -> String {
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

    nonisolated private static func browserResultsFromPropertyList(_ item: Any?) -> [String: Any]? {
        guard let dictionary = item as? [String: Any] ?? item as? NSDictionary as? [String: Any] else { return nil }
        let rawResults = dictionary[NSExtensionJavaScriptPreprocessingResultsKey]
            ?? dictionary["NSExtensionJavaScriptPreprocessingResultsKey"]
            ?? dictionary
        return rawResults as? [String: Any] ?? rawResults as? NSDictionary as? [String: Any]
    }

    nonisolated private static func browserResultsDescribePDF(_ results: [String: Any]) -> Bool {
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

    nonisolated private static func acceptsRegisteredIdentifier(_ identifier: String, suggestedName: String?) -> Bool {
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

    nonisolated private static func isSpokenMarginsPackage(_ candidate: ProviderCandidate) -> Bool {
        candidate.identifier == SpokenMarginsPackageHandoffStore.uniformTypeIdentifier
            || ((candidate.provider.suggestedName ?? "") as NSString).pathExtension.lowercased()
                == SpokenMarginsPackageHandoffStore.fileExtension
    }

    nonisolated private static func firstURL(in text: String) -> URL? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return detector?.matches(in: text, options: [], range: range).compactMap(\.url).first.flatMap(validatedWebURL)
    }

    nonisolated private static func firstWebURL(in value: Any) -> URL? {
        if let url = value as? URL {
            return validatedWebURL(url)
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

    nonisolated private static func validatedWebURL(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "https" else { return nil }
        return url
    }
}

private enum SourceLinkShareError: Error, LocalizedError {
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
