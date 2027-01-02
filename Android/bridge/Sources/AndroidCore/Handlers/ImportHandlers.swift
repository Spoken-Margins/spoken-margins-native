import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SessionKit
import SessionKitEPUB
import SessionKitFeeds
import SessionKitPersistence

/// Getting things into the Library: links, pasted text and files. Each method does what the iPhone app does for the
/// same input, through the same SessionKit code. Kotlin does only what iPhone does with an Apple framework: loading a
/// web page in a web view, reading a PDF's glyphs, reading an audio file's tags.
enum ImportHandlers {
    /// What happened, for Kotlin to show or to carry on with.
    struct Outcome: Encodable {
        /// `added`, `packet`, `failed`, `page` (read this page in a web view, then `import.page`), `pdf` (download this
        /// PDF, then `import.pdf`), `pdfFile` (read this file's PDF, then `import.pdf`), `audio` (read this file's tags,
        /// then `import.audio`), `choose` (more than one episode matches).
        var status: String
        var itemId: String?
        var title: String?
        var alreadyHere: Bool?
        var path: String?
        var url: String?
        var message: String?
        var showFeedURL: String?
        var showTitle: String?
        var candidates: [Candidate]?
        /// A PDF's tables and figures, for Kotlin to cut out of its pages.
        var floats: [PageRegion]?
        /// The pages of a scanned PDF for Kotlin to draw and read, then call `import.pdf` again.
        var pages: [Int]?

        static func added(_ id: String, title: String, alreadyHere: Bool = false) -> Outcome {
            Outcome(status: "added", itemId: id, title: title, alreadyHere: alreadyHere)
        }
        static func failed(_ message: String) -> Outcome { Outcome(status: "failed", message: message) }
    }

    struct PageRegion: Encodable { let id: String; let pageIndex: Int; let x: Double, y: Double, width: Double, height: Double }

    struct Candidate: Encodable {
        let audioURL: String
        let title: String
        let showTitle: String?
        let publishedAt: String?
        let durationMs: Int?
        let confidence: Double
    }

    struct Content: Decodable { let content: String }
    struct Classified: Encodable { let kind: String; var url: String?; var title: String?; var body: String?; var message: String? }
    struct PastedText: Decodable { var title: String?; let text: String }
    struct Link: Decodable { let url: String; var audioURL: String?; var surface: String? }
    struct PickedFile: Decodable { let path: String; let displayName: String; var mimeType: String? }
    struct Page: Decodable {
        /// The address the listener asked for, and what the page reader returned (`browserTextCapture.js`'s payload).
        let requestedURL: String
        let url: String
        let title: String
        var author: String?
        var publishedAt: String?
        let text: String
        /// The page's `og:image`, shown as the item's picture.
        var imageURL: String?
    }
    struct PageAddress: Decodable { let url: String }
    /// How to read one page: iPhone's choice of rules, scripts and browser identity.
    struct PageSetup: Encodable {
        /// `article`, `chatgpt` or `claude`.
        let kind: String
        var userAgent: String?
        var startScript: String?
        var readScript: String?
    }
    /// The addresses the page's own frame has gone to after the requested one, the newest last.
    struct Navigation: Decodable { let requested: String; let urls: [String] }
    struct Refused: Encodable { var message: String? }
    struct FilePath: Decodable { let path: String }
    struct LinkListReply: Encodable {
        struct Entry: Encodable { let url: String; var title: String?; let follow: Bool }
        var title: String?
        let entries: [Entry]
        var note: String?
        var problem: String?
    }
    struct LinkListAnswer: Encodable { var list: LinkListReply? }
    struct SharedChat: Decodable { let kind: String; let url: String; let source: String; var title: String? }
    struct Audio: Decodable {
        struct Chapter: Decodable { let title: String; let startMs: Int; let endMs: Int }
        let path: String
        let displayName: String
        var title: String?
        var author: String?
        let durationMs: Int
        var chapters: [Chapter]?
    }
    struct Crop: Decodable { let x: Double, y: Double, width: Double, height: Double; let pageWidth: Int, pageHeight: Int }
    struct CropReply: Encodable { var x: Int?, y: Int?, width: Int?, height: Int?, outputWidth: Int?, outputHeight: Int? }
    struct PageSize: Decodable { let width: Double, height: Double }
    struct Scale: Encodable { let scale: Double }
    struct Clips: Decodable { let itemId: String; let clips: [String: Data] }

    static let table: [String: CoreHandler] = [
        "import.classify": method { (input: Content) in classify(input.content) },
        "import.text": method { (input: PastedText) in try reporting { try pasted(input) } },
        "import.link": method { (input: Link) in await link(input) },
        "import.pageSetup": method { (input: PageAddress) in try pageSetup(input.url) },
        "import.navigation": method { (input: Navigation) in try navigation(input) },
        "import.sharedChat": method { (input: SharedChat) in try reporting { try sharedChat(input) } },
        "import.page": method { (input: Page) in try reporting { try page(input) } },
        "import.linkList": method { (input: FilePath) in LinkListAnswer(list: try linkList(input.path)) },
        "import.file": method { (input: PickedFile) in await reportingAsync { try await file(input) } },
        "import.audio": method { (input: Audio) in try reporting { try audio(input) } },
        "import.pdf": method { (input: PDFImport.Input) in try reporting { try PDFImport.run(input) } },
        "import.pdfPageScale": method { (input: PageSize) in
            Scale(scale: PDFClipGeometry.pageScale(width: input.width, height: input.height))
        },
        "import.pdfCrop": method { (input: Crop) in
            let region = PDFNormalizedRect(x: input.x, y: input.y, width: input.width, height: input.height)
            let crop = PDFClipGeometry.crop(of: region, pageWidth: input.pageWidth, pageHeight: input.pageHeight)
            return CropReply(x: crop?.x, y: crop?.y, width: crop?.width, height: crop?.height,
                             outputWidth: crop?.outputWidth, outputHeight: crop?.outputHeight)
        },
        "import.pdfClips": method { (input: Clips) in
            let context = try CoreContext.current()
            let document = try context.store.loadStructuredDocument(itemId: input.itemId)
            try clipStore(context).replaceClips(input.clips, forItem: input.itemId, document: document)
            return Nothing()
        },
    ]

    // MARK: - Shared

    /// One import writes at a time, so two shares of one address can't both find nothing and write over each other.
    static let gate = NSLock()

    /// iPhone runs imports through `SessionEngine`, which holds no state an import needs, so each one gets its own.
    static func engine(_ store: SQLiteSessionStore) -> SessionEngine {
        SessionEngine(
            profile: RuntimeCapabilityProfile(
                id: "android-import", displayName: "Import",
                capabilities: ["sync": ["canonical_persistence", "browser_session_handoff"]]),
            repository: store)
    }

    static func originals(_ context: CoreContext) -> ItemOriginalStore {
        ItemOriginalStore(root: context.files.appendingPathComponent(ItemOwnedFiles.itemOriginalsRoot, isDirectory: true))
    }

    static func clipStore(_ context: CoreContext) -> PDFClipStore {
        PDFClipStore(directory: context.files.appendingPathComponent("SpokenMargins/\(ItemOwnedFiles.pdfClipsRoot)", isDirectory: true))
    }

    /// An import that can't be done is an answer in the listener's words, as on iPhone, not an error.
    static func reporting(_ run: () throws -> Outcome) throws -> Outcome {
        do { return try gate.withLock(run) } catch let failure as CoreFailure { throw failure } catch {
            return .failed(ListenerErrorText.message(for: error))
        }
    }

    static func reportingAsync(_ run: () async throws -> Outcome) async -> Outcome {
        do { return try await run() } catch { return .failed(ListenerErrorText.message(for: error)) }
    }

    // MARK: - Paste

    static func classify(_ content: String) -> Classified {
        let found = PasteIntake.classify(content)
        // A club invite opens Join, as on iPhone (`ClipboardLinkOffer`): its page is never imported, which would also
        // keep the club's key in the Library. Asked first, because `/c/` sits on the share hosts too.
        switch found {
        case .shareLink(let url), .intake(.link(let url)):
            switch ClubIncomingLink.parse(url) {
            case .notAClubLink: break
            case .incompleteOrDamaged: return Classified(kind: "unusable", message: ClubWords.damagedLink)
            case .invite(let invite): return Classified(kind: "clubInvite", url: invite.url().absoluteString)
            }
        default: break
        }
        switch found {
        case .shareLink(let url): return Classified(kind: "shareLink", url: url.absoluteString)
        // Android has no quote link screen yet, so a quote link (#6922) is a web link here.
        case .quoteLink(let url), .intake(.link(let url)): return Classified(kind: "link", url: url.absoluteString)
        case .intake(.text(let title, let body)): return Classified(kind: "text", title: title, body: body)
        case .intake(.unusable(let reason)): return Classified(kind: "unusable", message: reason.message)
        }
    }

    /// iPhone's `importTextItem`.
    static func pasted(_ input: PastedText) throws -> Outcome {
        let store = try CoreContext.current().store
        guard !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failed(ClipboardIntakeUnusableReason.empty.message)
        }
        let itemId = "item-import-\(UUID().uuidString.lowercased())"
        let entered = (input.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let parsed = try ObsidianMarkdownParser.parse(
            fileName: entered.isEmpty
                ? "\(input.text.split(whereSeparator: \.isWhitespace).prefix(8).joined(separator: " ")).md" : "\(entered).md",
            contents: input.text,
            titleOverride: entered.isEmpty ? nil : entered)
        let map = parsed.deterministicListeningMap(itemId: itemId, policy: .authoredSections)
        var item = Item(
            id: itemId, title: entered.isEmpty ? parsed.title : entered, mediaType: "text", text: parsed.text,
            externalReference: DraftMatch.manualPasteReference, status: map == nil ? "needs_listening_map" : "ready",
            externalReferenceType: "manual")
        item.createdAt = Date()
        try store.saveItem(item)
        if let map { try store.saveListeningMap(map) }
        // A paste can be the next draft of a document here (#6006).
        if DraftMatch.takesPart(item),
           case .add(_, let draft) = try DraftImportPlanner.plan(item, fileNameStem: nil, repository: store, excluding: item.id),
           let link = draft.link {
            try store.saveDraftLink(link)
        }
        return .added(item.id, title: item.title)
    }

    // MARK: - Links

    /// The order of iPhone's `importSourceLinkInBackground` and `CopiedLinkRoute`: a friend's link, a PDF, a Google Doc,
    /// a podcast or feed, and otherwise the page as an article.
    static func link(_ input: Link) async -> Outcome {
        let trimmed = input.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .shareLink(let url) = PasteIntake.classify(trimmed) {
            return Outcome(status: "packet", url: url.absoluteString)
        }
        guard let link = SecureWebLink(trimmed) else { return .failed("Enter a valid podcast, RSS, article or audio link.") }
        let url = ArxivPaperLink.openingURL(for: link.url)
        if let doc = GoogleDocLink.parse(link.url.absoluteString) { return await googleDoc(doc) }
        if url.pathExtension.lowercased() == "pdf" { return Outcome(status: "pdf", url: url.absoluteString) }
        do {
            if link.wasPlainHTTP, SecureWebLink.isDirectAudio(link.url) { try await askForFirstByte(link.url) }
            let request = LinkResolutionRequest(
                id: "source-link-\(UUID().uuidString.lowercased())", inputURL: url.absoluteString,
                sourceSurface: input.surface ?? "paste_link", createdAt: Date())
            var result: LinkResolutionResult
            do {
                result = try await PublicPodcastLinkResolver().resolveAsync(request)
            } catch let error as URLError where error.code == .badServerResponse && url.scheme == "https" {
                // Podcast fetching collapses HTTP errors into this; the page reader reports the site's own status.
                return Outcome(status: "page", url: url.absoluteString)
            }
            if let chosen = input.audioURL, let candidate = result.candidates.first(where: { $0.audioURL == chosen }) {
                result.status = .playable
                result.selectedCandidate = candidate
            }
            let playable = result.candidates.filter { $0.audioURL.flatMap(URL.init(string:))?.scheme?.lowercased() == "https" }
            if result.status == .needsReview, playable.count > 1 {
                return Outcome(status: "choose", url: url.absoluteString, candidates: playable.compactMap { candidate in
                    candidate.audioURL.map {
                        Candidate(audioURL: $0, title: candidate.title, showTitle: candidate.showTitle,
                                  publishedAt: candidate.publishedAt, durationMs: candidate.durationMs,
                                  confidence: candidate.confidence)
                    }
                })
            }
            switch CopiedLinkRoute.of(copiedURL: request.inputURL, result: result) {
            case .pdf: return Outcome(status: "pdf", url: url.absoluteString)
            case .article: return Outcome(status: "page", url: url.absoluteString)
            case .show, .episode, .notAdded: break
            }
            guard result.status == .playable else {
                return .failed(SourceLinkFailureMessage.text(
                    status: result.status.rawValue, reason: result.failureReason,
                    provider: result.originalLink.provider ?? result.candidates.first?.sourceLink.provider))
            }
            let resolved = result
            let item = try gate.withLock {
                try engine(try CoreContext.current().store)
                    .importResolvedSourceLinkInBackground(request, result: resolved, listenerAdded: true)
            }
            guard let item else { return .failed("This link did not expose playable audio.") }
            if let art = ItemArtworkStore.ImportedArt(resolved.selectedCandidate) {
                gate.withLock { recordArtwork(item.id, itemImageURL: art.itemImageURL, sourceImageURL: art.showImageURL) }
            }
            var outcome = Outcome.added(item.id, title: item.title)
            if let show = ShowLinkRule.offer(copiedURL: request.inputURL, result: resolved) {
                outcome.showFeedURL = show.feedURL.absoluteString
                outcome.showTitle = show.title
            }
            return outcome
        } catch {
            if PendingHandoffRetryPolicy.isNotSecure(error) { return .failed(SecureWebLink.notSecureReason) }
            return .failed(ListenerErrorText.message(for: error))
        }
    }

    /// iPhone's `SecureAudioProbe`: a direct audio link shared as plain `http` is asked over https first.
    static func askForFirstByte(_ url: URL) async throws {
        var request = URLRequest(url: url)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        request.timeoutInterval = 30
        _ = try await URLSession.shared.data(for: request)
    }

    static func googleDoc(_ link: GoogleDocLink) async -> Outcome {
        await reportingAsync {
            let folder = try CoreContext.current().cache.appendingPathComponent("google-docs", isDirectory: true)
            switch await GoogleDocExportFetcher.fetch(link, into: folder) {
            case .file(let fileURL, let name):
                defer { try? FileManager.default.removeItem(at: fileURL) }
                return try await file(PickedFile(path: fileURL.path, displayName: name))
            case .needsSignIn:
                return .failed("This Google Doc is private. In Google Docs, use Share and export, then Send a copy, "
                    + "choose Word, and pick Spoken Margins.")
            case .unavailable: return .failed("Google didn't answer just now. Try again in a moment.")
            case .tooLarge: return .failed("This Google Doc is too large to add. Try splitting it into smaller documents.")
            case .failed(let error): return .failed(ListenerErrorText.message(for: error))
            }
        }
    }

    /// iPhone's readable-page import: the captured Markdown goes through `BrowserTextImporter`.
    static func page(_ input: Page) throws -> Outcome {
        guard !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failed("No readable article text was found.")
        }
        guard input.text.utf8.count <= 1_024 * 1_024 else { return .failed("The article exceeds the 1 MB safety limit.") }
        // A check page's words are never the article (#7202), as on iPhone.
        guard !BrowserCheckPage.isCheck(title: input.title, text: input.text) else { return .failed(BrowserCheckPage.reason) }
        let handoff = BrowserTextHandoff(
            captureMode: .readablePage,
            source: BrowserTextSource(url: input.url, title: input.title, author: input.author, publishedAt: input.publishedAt),
            text: input.text,
            contentFormat: .markdown,
            requestedContinuation: BrowserTextContinuation(startSession: false, preferredPlaybackOwner: "app"))
        let item = try engine(try CoreContext.current().store).importBrowserTextInBackground(handoff)
        recordArtwork(item.id, itemImageURL: input.imageURL)
        return .added(item.id, title: item.title)
    }

    /// iPhone keeps pictures beside the database (#3864), never in it. Nothing is fetched here.
    static func recordArtwork(_ itemId: String, itemImageURL: String?, sourceImageURL: String? = nil) {
        guard itemImageURL != nil || sourceImageURL != nil, let context = try? CoreContext.current() else { return }
        var file = ItemArtworkFile(file: context.files.appendingPathComponent(ItemArtworkStore.fileName))
        file.update { $0.recordItem(id: itemId, itemImageURL: itemImageURL, sourceImageURL: sourceImageURL) }
    }

    static func pageSetup(_ address: String) throws -> PageSetup {
        guard let url = URL(string: address), url.scheme == "https" else { throw CoreFailure("invalid_url", "Article links must use https.") }
        if ClaudeSharedPage.matches(url) {
            return PageSetup(kind: "claude", startScript: ClaudeSharedPage.snapshotHookScript, readScript: ClaudeSharedPage.snapshotReadScript)
        }
        return PageSetup(kind: ChatGPTSharedPage.matches(url) ? "chatgpt" : "article",
                         userAgent: ReadablePageBrowserIdentity.userAgent(for: url))
    }

    /// `ReadablePageNavigationRules`, replayed over the page's navigations so far. The message is iPhone's.
    static func navigation(_ input: Navigation) throws -> Refused {
        guard let requested = URL(string: input.requested) else { return Refused(message: "Article links must use https.") }
        var rules = ReadablePageNavigationRules(requestedURL: requested)
        for address in input.urls {
            switch rules.decide(url: URL(string: address), targetIsMainFrame: true, isRedirect: true) {
            case .load, .skipFrame: continue
            case .refuse(.pageLeftHTTPS): return Refused(message: "The article page moved to an address that isn't secure (HTTPS).")
            case .refuse(.handedToAnotherApp): return Refused(message: "The site tried to open the page in another app instead of showing it here.")
            case .refuse(.tooManyRedirects): return Refused(message: "The article redirected more than five times.")
            case .refuse(.signInRequired): return Refused(message: "The site asked for a sign-in.")
            }
        }
        return Refused()
    }

    static func sharedChat(_ input: SharedChat) throws -> Outcome {
        guard let url = URL(string: input.url) else { return .failed("Article links must use https.") }
        let handoff = input.kind == "claude"
            ? try ClaudeSharedPage.handoff(fromSnapshot: input.source, url: url)
            : try ChatGPTSharedPage.handoff(fromPageSource: input.source, url: url, pageTitle: input.title)
        let item = try engine(try CoreContext.current().store).importBrowserTextInBackground(handoff)
        return .added(item.id, title: item.title)
    }

    // MARK: - Files

    static func file(_ input: PickedFile) async throws -> Outcome {
        var url = URL(fileURLWithPath: input.path)
        var name = input.displayName
        // A provider may give a name with no extension; the type it declares then names one.
        if (name as NSString).pathExtension.isEmpty, let added = fileExtension(forMimeType: input.mimeType) {
            name += ".\(added)"
        }
        let type = (name as NSString).pathExtension.lowercased()
        switch type {
        case "spokenmargins": return Outcome(status: "packet", path: input.path)
        case "pdf": return Outcome(status: "pdfFile", path: input.path)
        case "mp3", "m4a", "m4b", "mp4", "aac", "wav", "ogg", "opus", "flac": return Outcome(status: "audio", path: input.path)
        case "json": return try reporting { try listeningEdition(url) }
        case "epub", "docx", "doc", "md", "markdown", "txt", "vtt", "srt", "": break
        default:
            guard input.mimeType?.hasPrefix("text/") == true else {
                return .failed("Spoken Margins can't add .\(type) files. Choose a PDF, EPUB, Word, Markdown, text or audio file.")
            }
        }
        let context = try CoreContext.current()
        // Everything below reads the name from the path, so a private copy under another name is given the real one.
        if url.lastPathComponent != name {
            let folder = context.cache.appendingPathComponent("import-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let named = folder.appendingPathComponent((name as NSString).lastPathComponent)
            do { try FileManager.default.copyItem(at: url, to: named) } catch {
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
            url = named
        }
        defer { if url.path != input.path { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }
        if type == "epub" { return try gate.withLock { try epub(url, context: context) } }
        if TranscriptPickImport.isCandidate(url) {
            let picked = try await TranscriptPickImport.run(urls: [url], store: context.store, docxText: { try DocxPlainText.text(from: $0) })
            if let added = picked.added.first { return .added(added.itemId, title: added.title, alreadyHere: added.readded) }
            if let refusal = picked.refusals.first { return .failed(refusal.errorDescription ?? ListenerErrorText.fallback) }
        }
        return try gate.withLock { try document(url, context: context) }
    }

    /// iPhone's Listening Edition import: the source and its map. A source that already has a different map keeps it.
    static func listeningEdition(_ url: URL) throws -> Outcome {
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
        guard size <= 8 * 1_024 * 1_024 else { return .failed("This file is too large to be a Listening Edition.") }
        let edition = try ListeningEdition.decode(try Data(contentsOf: url))
        let store = try CoreContext.current().store
        let itemId = edition.itemID
        let existing = try? store.loadItem(id: itemId)
        let map = edition.listeningMap()
        if existing != nil, let kept = try store.loadListeningMap(itemId: itemId), kept.overview != map.overview {
            return .failed("This source already has a different Listening Map, which was kept.")
        }
        if existing == nil {
            var item = Item(id: itemId, title: edition.title, mediaType: "text", text: edition.text,
                            externalReference: edition.sourceURL, status: "ready", externalReferenceType: "url")
            item.createdAt = Date()
            try store.saveItem(item)
        }
        try store.saveListeningMap(map)
        return .added(itemId, title: edition.title, alreadyHere: existing != nil)
    }

    /// A link list (#3767), or nil when the file is some other JSON.
    static func linkList(_ path: String) throws -> LinkListReply? {
        let url = URL(fileURLWithPath: path)
        let size = (try FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue ?? 0
        guard size <= 8 * 1_024 * 1_024 else { return nil }
        switch LinkListFile.recognize(try Data(contentsOf: url)) {
        case .notALinkList: return nil
        case .rejected(let message): return LinkListReply(entries: [], problem: message)
        case .linkList(let list):
            return LinkListReply(
                title: list.title,
                entries: list.entries.map { .init(url: $0.url, title: $0.title, follow: $0.follow) },
                note: LinkListFile.skippedNote(list.skipped))
        }
    }

    static func fileExtension(forMimeType mimeType: String?) -> String? {
        switch mimeType?.lowercased() {
        case "application/pdf": "pdf"
        case "application/epub+zip": "epub"
        case "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx"
        case "application/msword": "doc"
        case "text/markdown": "md"
        case "text/plain": "txt"
        case "audio/mpeg": "mp3"
        case "audio/mp4", "audio/x-m4a": "m4a"
        case "application/vnd.spokenmargins.package+zip": "spokenmargins"  // what this app and the iPhone send
        case "application/zip+spokenmargins", "application/vnd.spokenmargins": "spokenmargins"
        default: nil
        }
    }

    /// A Word, Markdown or text file, as iPhone's `prepareObsidianImports` and `saveObsidianImports` handle it.
    static func document(_ url: URL, context: CoreContext) throws -> Outcome {
        let imported: ImportedSourceText
        let isWord = WordDocumentImport.handles(url)
        if isWord {
            imported = try WordDocumentImport.read(url: url).imported
        } else {
            let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue ?? 0
            if size > PlainTextFileDecoding.appMaximumBytes {
                throw PlainTextFileRefusal(.tooLarge(megabytes: PlainTextFileDecoding.appMaximumBytes / 1_000_000), fileName: url.lastPathComponent)
            }
            guard let text = PlainTextFileDecoding.decode(try Data(contentsOf: url)) else {
                throw PlainTextFileRefusal(.unreadable, fileName: url.lastPathComponent)
            }
            imported = ImportedSourceText(text: text, documentStructure: nil)
        }
        let prepared = try SourceFileItemBuilder.prepare(
            imported, fileURL: url, itemId: SourceFileItemBuilder.newItemId(fileName: url.lastPathComponent), createdAt: Date())
        let outcome = try save(prepared, context: context)
        if isWord, outcome.alreadyHere != true, let id = outcome.itemId {
            // The original stays beside the item, for exporting comments into it later. The item is saved either way.
            let store = originals(context)
            if let staged = try? store.stage(copying: url, itemId: id, kind: .docx) { _ = try? store.commit(staged) }
        }
        return outcome
    }

    /// Writes a prepared file: the same words already here are reopened, a revised draft is linked to the one before.
    static func save(_ prepared: PreparedObsidianImport, context: CoreContext) throws -> Outcome {
        let store = context.store
        var draft: DraftImportResult?
        if DraftMatch.takesPart(prepared.item) {
            switch try DraftImportPlanner.plan(
                prepared.item, fileNameStem: DraftMatch.fileNameStem(prepared.item.externalReference), repository: store,
                document: prepared.structuredDocument) {
            case .alreadyHere(var existing):
                existing.deletedAt = nil
                existing = ItemFinishedRule.addedAgain(existing, at: Date())
                try store.saveItem(existing)
                return .added(existing.id, title: existing.title, alreadyHere: true)
            case .add(_, let planned):
                draft = planned
            }
        }
        try store.saveItem(prepared.item)
        if let map = prepared.listeningMap { try store.saveListeningMap(map) }
        if let document = prepared.structuredDocument {
            try store.saveStructuredDocument(document, itemId: prepared.item.id)
        }
        if let link = draft?.link { try store.saveDraftLink(link) }
        return .added(prepared.item.id, title: prepared.item.title)
    }

    /// iPhone's `LocalSourceImporter.importEPUB`.
    static func epub(_ url: URL, context: CoreContext) throws -> Outcome {
        let itemId = "epub-\(UUID().uuidString.lowercased())"
        let destination = try ownedCopy(url, root: ItemOwnedFiles.sourceDocumentsRoot, name: "\(itemId).epub", context: context)
        do {
            let parsed = try EPUBParser().parse(url: destination.url, itemId: itemId, sourceDocumentId: "document-\(itemId)")
            let item = Item(
                id: itemId, title: parsed.package.title, mediaType: "epub", text: parsed.text,
                externalReference: destination.url.absoluteString, status: "ready", externalReferenceType: "epub",
                author: parsed.package.author, sourceTitle: parsed.package.title, createdAt: Date())
            try context.store.publishImportedSource(
                item: item, canonicalSource: parsed.package, listeningMap: parsed.package.derivedListeningMap(), audioAsset: nil,
                ownedAsset: OwnedOfflineAsset(
                    id: "source-asset-\(itemId)", itemId: itemId, category: .sourceDocument,
                    relativePath: "\(ItemOwnedFiles.sourceDocumentsRoot)/\(itemId).epub", byteCount: destination.bytes,
                    checksumSHA256: destination.checksum, isReproducible: false))
            return .added(item.id, title: item.title)
        } catch {
            try? FileManager.default.removeItem(at: destination.url)
            throw error
        }
    }

    /// iPhone's `LocalSourceImporter.importAudiobook`; Kotlin has read the duration, tags and chapters.
    static func audio(_ input: Audio) throws -> Outcome {
        let context = try CoreContext.current()
        guard input.durationMs > 0 else { return .failed("This audio file has no playable duration.") }
        let source = URL(fileURLWithPath: input.path)
        var type = (input.displayName as NSString).pathExtension.lowercased()
        if type.isEmpty { type = "mp3" }
        let itemId = "audiobook-\(UUID().uuidString.lowercased())"
        let checksum = try SourceCatalogVerifier.sha256(ofFileAt: source)
        guard try !context.store.loadOwnedOfflineAssets().contains(where: { $0.category == .audiobook && $0.checksumSHA256 == checksum })
        else { return .failed("This audio file is already in the library.") }
        let copy = try ownedCopy(source, root: ItemOwnedFiles.audiobooksRoot, name: "\(itemId).\(type)", context: context)
        let fallback = (input.displayName as NSString).deletingPathExtension
        let title = input.title.flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        let address = copy.url.absoluteString
        do {
            let item = Item(
                id: itemId, title: title, mediaType: "audiobook", text: nil, externalReference: address, status: "ready",
                externalReferenceType: "audiobook",
                media: ItemMedia(sourceType: .nativeMediaFile, url: address, durationMs: input.durationMs, nativeMediaId: "audiobook-audio-\(itemId)"),
                author: input.author, sourceTitle: title, createdAt: Date())
            let chapters = (input.chapters ?? []).enumerated().map { index, chapter in
                AudioAssetChapter(id: "embedded-chapter-\(index + 1)", title: chapter.title, startMs: chapter.startMs, endMs: chapter.endMs)
            }
            let asset = AudioAsset(
                id: "audiobook-audio-\(itemId)", itemId: itemId, audioSourceType: .nativeMediaFile, availability: .localPhone,
                url: address, durationMs: input.durationMs, title: title, subtitle: input.author, chapters: chapters)
            try context.store.publishImportedSource(
                item: item, canonicalSource: nil, listeningMap: nil, audioAsset: asset,
                ownedAsset: OwnedOfflineAsset(
                    id: "audiobook-owned-\(itemId)", itemId: itemId, category: .audiobook,
                    relativePath: "\(ItemOwnedFiles.audiobooksRoot)/\(copy.url.lastPathComponent)", byteCount: copy.bytes,
                    checksumSHA256: copy.checksum, isReproducible: false, protections: [.importedAudiobook]))
            return .added(item.id, title: item.title)
        } catch {
            try? FileManager.default.removeItem(at: copy.url)
            throw error
        }
    }

    struct OwnedCopy { let url: URL; let bytes: Int64; let checksum: String }

    static func ownedCopy(
        _ source: URL, root: String, name: String, context: CoreContext,
        copy: (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    ) throws -> OwnedCopy {
        let folder = context.files.appendingPathComponent(root, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(name)
        do {
            try copy(source, destination)
            let bytes = (try FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
            return OwnedCopy(url: destination, bytes: bytes, checksum: try SourceCatalogVerifier.sha256(ofFileAt: destination))
        } catch {
            // A full disk leaves part of a file, which nothing would ever find again.
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }
}
