import Foundation
import SessionKit
import SessionKitPersistence

/// Google Doc links (#2998): the model's thin calls into `GoogleDocImport`. An open Doc's Word export goes through the
/// same Word import Files uses; a private Doc shows the copy steps where the listener is (the Add sheet's page), or a
/// banner with Show how when the link came from another app. No logic about Docs lives on the model itself.
extension Gate1AppModel {
    /// The listener's own link paths (the Link page, Paste & go, a link list, the URL-scheme handoff). Answers like
    /// `importSourceLinkAsync`: true when the Doc is in the Library.
    func importGoogleDocLink(_ link: GoogleDocLink, urlString: String, sourceSurface: String, startSession: Bool) async -> Bool {
        statusMessage = "Opening the Google Doc…"
        switch await GoogleDocImport.fetch(link) {
        case .file(let fileURL, let folder):
            let added = await importGoogleDocExport(fileURL)
            await Self.discardGoogleDocExport(folder)
            return added
        case .needsSignIn:
            switch sourceSurface {
            case "paste" where isAddSourceSheetShowing:
                // The Add sheet swaps its content for the copy steps (`ExperienceAddSourceFlow`). Closed meanwhile (the
                // fetch can take 20 s), or a Retry from the banner: the banner with Show how instead.
                googleDocSteps = link.documentURL
            case "link_list":
                // One of several links: counted in the list's own summary, with no page of its own.
                lastError = GoogleDocImport.privateReason
            default:
                reportPrivateGoogleDoc(link.documentURL)
            }
            return false
        case .unavailable:
            reportFailure(GoogleDocImport.unavailableMessage, retry: .init(key: "sourceLink") { [weak self] in
                // The retry every link failure offers (`importSourceLinkAsync`): the link goes back through the Link form.
                self?.sourceLinkURL = urlString
                _ = self?.beginSourceLinkImportFromForm(startSession: startSession)
            })
            return false
        case .tooLarge:
            reportFailure(TranscriptImportMessage(.tooLarge, fileName: "Google Doc").errorDescription ?? GoogleDocImport.unavailableMessage)
            return false
        case .failed(let error):
            reportFailure(error, context: "Source link import failed", retry: .init(key: "sourceLink") { [weak self] in
                // The retry every link failure offers (`importSourceLinkAsync`): the link goes back through the Link form.
                self?.sourceLinkURL = urlString
                _ = self?.beginSourceLinkImportFromForm(startSession: startSession)
            })
            return false
        }
    }

    /// A shared link drained in the background (`importSourceLinkInBackground`, the share extension's link handoff). The
    /// export is left in the transcript handoff folder, and the same pass's transcript drain adds it: the one Word rule
    /// every entry point shares, with its own banner and item ids. So this answers nil for an open Doc. A private Doc throws
    /// `GoogleDocNeedsSignInError`, which drops the payload and shows the later banner; a Google that doesn't answer leaves
    /// the link waiting, as no connection does.
    func importGoogleDocInBackground(_ link: GoogleDocLink) async throws -> String? {
        switch await GoogleDocImport.fetch(link) {
        case .file(let fileURL, let folder):
            do {
                let handoffs = try resolvedTranscriptHandoffFolder()
                try await Self.offMain { _ = try handoffs.save(from: fileURL, originalName: fileURL.lastPathComponent) }
            } catch {
                await Self.discardGoogleDocExport(folder)
                throw error
            }
            await Self.discardGoogleDocExport(folder)
            return nil
        case .needsSignIn:
            throw GoogleDocNeedsSignInError(documentURL: link.documentURL.absoluteString)
        case .unavailable:
            throw URLError(.cannotConnectToHost)
        case .tooLarge:
            throw TranscriptImportMessage(.tooLarge, fileName: "Google Doc")
        case .failed(let error):
            throw error
        }
    }

    /// The fetched export's temporary folder, removed off the main thread once the import has its copy.
    nonisolated static func discardGoogleDocExport(_ folder: URL) async {
        _ = try? await offMain { try FileManager.default.removeItem(at: folder) }
    }

    /// "That Google Doc is private, so it wasn't added." with Show how, which opens the copy steps as a sheet. A result
    /// that arrives in the background never takes over the screen by itself.
    func reportPrivateGoogleDoc(_ documentURL: URL) {
        reportWarning(GoogleDocImport.privateMessage, action: UserFeedbackEvent.Action(
            title: "Show how",
            accessibilityLabel: "Show how to send a copy from Google Docs",
            identifier: "feedback.googleDoc.showHow",
            perform: { [weak self] in self?.googleDocStepsSheet = documentURL }))
    }

    /// The Word import Files uses, awaited: the export is a `.docx` named as Google named it, so a transcript becomes a
    /// transcript and notes become a document, each titled short when the name is Meet's.
    private func importGoogleDocExport(_ fileURL: URL) async -> Bool {
        let outcome: TranscriptPickOutcome = await withCheckedContinuation { continuation in
            var route = TranscriptPickRoute(securityScopedURLs: [])
            route.navigatesWhenFinished = false
            route.onFinished = { continuation.resume(returning: $0) }
            importFilesWithTranscriptRule(urls: [fileURL], route: route)
        }
        return !outcome.itemIds.isEmpty
    }

    /// The share drain's document import (#2998, one Word rule): a Word file that isn't a transcript is added as a
    /// document, under the name it was shared with, the way + › Files adds it. Throws when the file can't be read.
    nonisolated static func importSharedWordDocument(
        _ dataURL: URL, fileName: String, store: SQLiteSessionStore, originalStore: PDFOriginalStore?,
        clipStore: PDFClipStore?, stillListeningItemIds: Set<String>
    ) async throws -> TranscriptHandoffDrain.ImportedDocument {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SharedWordDocuments", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let named = folder.appendingPathComponent((fileName as NSString).lastPathComponent)
        try FileManager.default.copyItem(at: dataURL, to: named)
        // The id a pick from Files gives (`obsidianItemId`), so a shared Word file is the same kind of item.
        let base = (named.lastPathComponent as NSString).deletingPathExtension.lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let itemId = "item-obsidian-\(Int(Date().timeIntervalSince1970))-0-\(base.isEmpty ? "clip" : base)"
        let batch = await prepareObsidianImports([ObsidianImportRequest(url: named, itemId: itemId)], originalStore: originalStore)
        // A file that can't be read is an answer (the drain refuses it); a store that can't save is not (it keeps the file).
        guard batch.failures.isEmpty, !batch.prepared.isEmpty else {
            throw TranscriptImportMessage(.docxUnreadable, fileName: fileName)
        }
        let saved = saveObsidianImports(
            batch.prepared, staged: batch.staged, originalStore: originalStore, store: store, clipStore: clipStore,
            stillListeningItemIds: stillListeningItemIds)
        guard let item = saved.imported.first ?? saved.alreadyHere.first else {
            throw SessionKitError.persistenceFailed(saved.rawFailures.first ?? "The document could not be saved.")
        }
        return .init(itemId: item.id, title: item.title)
    }
}
