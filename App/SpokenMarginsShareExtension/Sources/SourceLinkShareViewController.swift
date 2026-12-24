import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class SourceLinkShareViewController: UIViewController, @unchecked Sendable {
    /// Which representation of the share becomes which hand-off lives in `ShareSheetRouting` (#6531), a file the app's
    /// tests compile too. This controller shows the card, writes the result and records the diagnostics.
    private typealias SharedImport = ShareSheetRouting.SharedImport
    private typealias BrowserTextSharePayload = ShareSheetRouting.BrowserTextSharePayload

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
            // The batch commit (a move and its record) runs on `handoffQueue`, off the card's thread (#6534).
            guard index < providers.count else { SourceLinkShareViewController.handoffQueue.async { self.finish() }; return }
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
                let attachment = attachments[index]
                provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                    // The provider's file lasts only for this call, so the copy happens here, under the file's own name
                    // when the share gave none (Files does, for several files).
                    let name = SharedFileShare.documentFileName(planned: fileName, attachment: attachment, loadedFileName: url?.lastPathComponent)
                    let copied = url.map { (try? batch.add(from: $0, fileName: name)) != nil } ?? false
                    DispatchQueue.main.async {
                        if copied {
                            self.report.batchedNames.append(name)
                            self.sent("document")
                        } else {
                            self.fail(name, route: "document")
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
                let candidate = ShareSheetRouting.ProviderCandidate(provider: provider, identifier: identifier)
                provider.loadFileRepresentation(forTypeIdentifier: identifier) { url, _ in
                    let copied: Bool
                    if let url, case .content = ShareSheetRouting().audioOutcome(copying: url, candidate: candidate) {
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
        // The record is written on `handoffQueue`, as a single share's is (#6534); Done waits for that queue.
        Self.handoffQueue.async {
            guard let containerURL = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: SourceLinkHandoffStore.appGroupIdentifier
            ) else { return }
            try? record.save(inAppGroupRoot: containerURL)
        }
        if let words = SharedFileShare.sentText(sent: report.sent, failedNames: report.failedNames, others: report.others) {
            showSaved(words)
        } else {
            showError(SharedFileShare.nothingSentText)
        }
    }

    private var didProcess = false
    /// Each attachment's registered types, for the share diagnostics (#271).
    private var sharedAttachmentTypes: [[String]] = []
    /// What each tried representation yielded, for the share diagnostics (#5338).
    private let candidateTrace = ShareSheetRouting.CandidateTrace()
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
    /// A claimed Doc export is being copied on `handoffQueue`; Done waits for it (#6534).
    private var googleDocCopying = false
    private var closeAfterGoogleDocCopy = false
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
        // Swiped away while a Doc opens: the link handoff stays for the app, as Done keeps it (#2998), and the app is
        // pinged as Done pings it, so an app already in front fetches it once its hold ends (#6529).
        if googleDocTask != nil, !googleDocFinished { HandoffWrittenSignal.post() }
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
        // The hand-off is written off the main thread (#6534): a long page's JSON encode and write made the card hitch.
        // The card changes only on main, and only after the write came back, so "Sent" never shows for a failed write.
        extractSharedImport { [weak self] result in
            Self.handoffQueue.async {
                let outcome = Self.writeHandoff(result)
                DispatchQueue.main.async {
                    self?.show(outcome, for: result)
                }
            }
        }
    }

    /// Where the share's file work runs (#6534): the hand-off writes, the share record and the Google Doc copy. One serial
    /// queue, so the writes land in the order they were made, as they did on main.
    nonisolated private static let handoffQueue = DispatchQueue(label: "com.spokenmargins.share.handoff", qos: .userInitiated)

    /// Runs file work on `handoffQueue` and comes back with its answer, for the Google Doc task (which runs on main).
    nonisolated private static func offMain<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            handoffQueue.async { continuation.resume(returning: work()) }
        }
    }

    private func extractSharedImport(completion: @escaping ExtractionCompletion) {
        let providers = extensionContext?.inputItems
            .compactMap { $0 as? NSExtensionItem }
            .flatMap { $0.attachments ?? [] } ?? []
        sharedAttachmentTypes = providers.map(\.registeredTypeIdentifiers)
        ShareSheetRouting().route(providers, trace: candidateTrace, completion: completion)
    }

    /// What writing a share's hand-off came to: made on `handoffQueue`, shown on main (#6534).
    private enum HandoffOutcome: Sendable {
        /// Written (or nothing to write): the card says `message`.
        case saved(String, handoffId: String?)
        /// The Doc's link hand-off is written; the Word export is tried next, on the card.
        case googleDoc(GoogleDocLink, handoffId: String, store: SourceLinkHandoffStore)
        case failed(Error)

        var handoffId: String? {
            switch self {
            case .saved(_, let handoffId): handoffId
            case .googleDoc(_, let handoffId, _): handoffId
            case .failed: nil
            }
        }
    }

    /// Writes the share's hand-off into the App Group. Never on main (#6534): a page payload is the whole page's text.
    nonisolated private static func writeHandoff(_ result: Result<SharedImport, Error>) -> HandoffOutcome {
        do {
            switch result {
            case .success(.sourceLink(let link)):
                let handoff = SourceLinkHandoff(
                    id: "source-link-\(UUID().uuidString)",
                    inputURL: link.url.absoluteString,
                    sourceSurface: "share_sheet",
                    startSession: false,
                    safariAddress: link.safariAddress,
                    sharedAsPlainHTTP: link.wasPlainHTTP ? true : nil
                )
                let handoffId = try SourceLinkHandoffStore.appGroup().save(handoff)
                return .saved("Sent link to Spoken Margins.", handoffId: handoffId)
            case .success(.remotePDF(let link)):
                let handoff = SourceLinkHandoff(
                    id: "source-link-\(UUID().uuidString)",
                    inputURL: link.url.absoluteString,
                    sourceSurface: "share_sheet_pdf",
                    startSession: false,
                    safariAddress: link.safariAddress
                )
                let handoffId = try SourceLinkHandoffStore.appGroup().save(handoff)
                return .saved("Sent PDF to Spoken Margins.", handoffId: handoffId)
            case .success(.localPDF(let inputURL, let sourceAddress)):
                let handoff = SourceLinkHandoff(
                    id: "source-link-\(UUID().uuidString)",
                    inputURL: inputURL,
                    sourceSurface: "share_sheet_pdf_file",
                    startSession: false,
                    sourceAddress: sourceAddress
                )
                let handoffId = try SourceLinkHandoffStore.appGroup().save(handoff)
                // A PDF saved from Google Docs under Meet's long name is called by its short title (#2998).
                let pdfName = URL(string: inputURL)?.lastPathComponent ?? ""
                if let short = MeetingDocTitle.shortTitle(forFileName: pdfName) {
                    return .saved("Sent \(TranscriptImportMessage.displayName(for: short)) to Spoken Margins.", handoffId: handoffId)
                }
                return .saved("Sent PDF to Spoken Margins.", handoffId: handoffId)
            case .success(.browserText(let payload)), .success(.sharedText(let payload)):
                do {
                    try saveBrowserText(payload)
                } catch {
                    throw ShareSheetRouting.textHandoffFailure(error, payload: payload)
                }
                return .saved("Sent \(payload.source.title) to Spoken Margins.", handoffId: payload.id)
            case .success(.spokenMarginsPackage):
                return .saved("Sent shared session to Spoken Margins. Open Spoken Margins to import it.", handoffId: nil)
            case .success(.transcriptFile(let name)):
                return .saved("Sent \(transcriptTitle(name)) to Spoken Margins.", handoffId: nil)
            case .success(.audioFile(let name)):
                return .saved("Sent \(transcriptTitle(name)) to Spoken Margins.", handoffId: nil)
            case .success(.googleDoc(let link, let inputURL)):
                // The link hand-off is written first, so swiping the card away loses nothing (#2998).
                let store = try SourceLinkHandoffStore.appGroup()
                let handoffId = try store.save(SourceLinkHandoff(
                    id: "source-link-\(UUID().uuidString)", inputURL: inputURL, sourceSurface: "share_sheet", startSession: false))
                return .googleDoc(link, handoffId: handoffId, store: store)
            case .failure(let error):
                return .failed(error)
            }
        } catch {
            return .failed(error)
        }
    }

    /// Shows what the write came to, on main, and leaves the share record for `handoffQueue` to write.
    private func show(_ outcome: HandoffOutcome, for result: Result<SharedImport, Error>) {
        switch outcome {
        case .saved(let message, _):
            showSaved(message)
        case .googleDoc(let link, let handoffId, let store):
            beginGoogleDoc(link, handoffId: handoffId, store: store)
        case .failed(let error):
            completeWithError(error)
        }
        var failure: Error?
        if case .failed(let error) = outcome { failure = error }
        let record = shareRecord(result, handoffId: outcome.handoffId, failure: failure)
        Self.handoffQueue.async {
            guard let containerURL = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: SourceLinkHandoffStore.appGroupIdentifier
            ) else { return }
            try? record.save(inAppGroupRoot: containerURL)
        }
    }

    /// What the share offered, what each tried representation yielded, which route won and the handoff it wrote to the
    /// App Group, so a lane run (#271) and the app's Diagnostics (#5338) can tell where a share stopped. Type
    /// identifiers, random ids and error codes only: no URLs, titles or text. Saved best effort; a failure never
    /// affects the share.
    private func shareRecord(_ result: Result<SharedImport, Error>, handoffId: String?, failure: Error?) -> ShareExtensionShareRecord {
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
        return ShareExtensionShareRecord(
            attachmentTypes: sharedAttachmentTypes,
            route: route,
            candidates: candidateTrace.candidates,
            handoffId: handoffId,
            errorCode: failureError.map(ShareExtensionShareRecord.failureCode)
        )
    }

    nonisolated private static func saveBrowserText(_ payload: BrowserTextSharePayload) throws {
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
        // Every "Sent" follows a hand-off written to the App Group: wake an app already in front (#6529).
        HandoffWrittenSignal.post()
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
        // Done while a Doc opens keeps the link handoff, so the app fetches it when it next comes forward, or now if it
        // is already in front (#6529).
        if googleDocTask != nil, !googleDocFinished { HandoffWrittenSignal.post() }
        googleDocFinished = true
        googleDocTask?.cancel()
        guard !didCompleteRequest else { return }
        // A claimed Doc copy runs to its end first: closed mid-copy, the extension could end with both the Word file and
        // the link it replaces, and the app would add the Doc twice (#6534).
        if googleDocCopying {
            closeAfterGoogleDocCopy = true
            return
        }
        didCompleteRequest = true
        // The request completes once every write queued before it (the hand-off, the share record) is done (#6534).
        Self.handoffQueue.async {
            DispatchQueue.main.async { self.extensionContext?.completeRequest(returningItems: nil) }
        }
    }

    // MARK: Google Docs (#2998)

    /// The longest the card waits for Google before it leaves the link for the app.
    /// The app holds the link a little longer than this, so a Doc is added once (#6529).
    nonisolated private static let googleDocCeiling: TimeInterval = GoogleDocShareHold.exportCeiling

    /// Starts a Google Doc share, once its link handoff is written (`writeHandoff`), so swiping the card away loses
    /// nothing; the link is replaced by the Word file when the export arrives, and deleted when the copy steps show, so the
    /// app won't fetch it again.
    private func beginGoogleDoc(_ link: GoogleDocLink, handoffId: String, store: SourceLinkHandoffStore) {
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
            // The share ends once: Done or a swipe before this point leaves the link for the app, and once claimed here
            // the copy runs to its end even if Done comes during it. The copy of an export of up to 10 MB runs off main
            // (#6534); the card changes on main after it.
            let claimed = self?.claimGoogleDocFinish() ?? false
            let finish: GoogleDocFinish? = await Self.offMain {
                defer { try? FileManager.default.removeItem(at: folder) }
                return claimed ? Self.keepGoogleDocExport(result, handoffId: handoffId, store: store) : nil
            }
            if let finish { self?.endGoogleDocCopy(finish) }
        }
    }

    /// What a Google Doc share came to, made off main and shown on it.
    private enum GoogleDocFinish: Sendable {
        case saved(String)
        case error(String)
        case signInSteps
    }

    /// Takes the end of a Google Doc share, once: false when Done, a swipe or the ceiling already ended it.
    private func claimGoogleDocFinish() -> Bool {
        guard !googleDocFinished, !didCompleteRequest else { return false }
        googleDocFinished = true
        googleDocCopying = true
        return true
    }

    /// The claimed copy is done: shows its end, or closes the card when Done came during it.
    private func endGoogleDocCopy(_ finish: GoogleDocFinish) {
        googleDocCopying = false
        if closeAfterGoogleDocCopy {
            // Done came during the copy, so no "Sent" shows; the Word file or the link it wrote still wakes an app in
            // front, as "Sent" would have (#6529).
            if case .saved = finish { HandoffWrittenSignal.post() }
            close()
        } else {
            showGoogleDocFinish(finish)
        }
    }

    /// Keeps the Word file, or removes the link handoff when the copy steps or a size refusal replace it. Never on main.
    nonisolated private static func keepGoogleDocExport(
        _ result: GoogleDocExportResult?,
        handoffId: String,
        store: SourceLinkHandoffStore
    ) -> GoogleDocFinish {
        switch result {
        case .file(let fileURL, let name):
            do {
                let folder = TranscriptHandoffFolder(baseDirectory: store.rootDirectory)
                try folder.save(from: fileURL, originalName: name)
                try? store.deletePayload(payloadID: handoffId)
                return .saved("Sent \(transcriptTitle(name)) to Spoken Margins.")
            } catch let message as TranscriptImportMessage where message.kind == .tooLarge {
                try? store.deletePayload(payloadID: handoffId)
                return .error(message.errorDescription ?? "")
            } catch {
                return .saved("Sent link to Spoken Margins.")
            }
        case .needsSignIn:
            try? store.deletePayload(payloadID: handoffId)
            return .signInSteps
        case .tooLarge:
            try? store.deletePayload(payloadID: handoffId)
            return .error(TranscriptImportMessage(.tooLarge, fileName: "Google Doc").errorDescription ?? "")
        case .unavailable, .failed, nil:
            // Offline, Google busy, or no answer in 8 s: the app tries the link when it next comes forward.
            return .saved("Sent link to Spoken Margins.")
        }
    }

    /// Ends a Google Doc share on the card: the Word file, the copy steps, or the link left for the app. Nothing when Done
    /// closed the card during the copy.
    private func showGoogleDocFinish(_ finish: GoogleDocFinish) {
        guard !didCompleteRequest else { return }
        switch finish {
        case .saved(let message): showSaved(message)
        case .error(let message): showError(message)
        case .signInSteps: showGoogleDocSteps()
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


    /// What the status line calls the file: its name without the extension, as the app titles the item.
    nonisolated private static func transcriptTitle(_ name: String) -> String {
        // Meet's long file names are called by their short title, as the app titles the item (#2998).
        if let short = MeetingDocTitle.shortTitle(forFileName: name) { return TranscriptImportMessage.displayName(for: short) }
        let stem = (name as NSString).deletingPathExtension
        return TranscriptImportMessage.displayName(for: stem.isEmpty ? name : stem)
    }

}
