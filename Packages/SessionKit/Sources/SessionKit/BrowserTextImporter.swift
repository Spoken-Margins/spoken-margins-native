#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// Where a re-imported PDF's move to the new extraction (C1 M3 step 5) is planned and written.
enum StructuredUpgradeMode: Sendable {
    /// Here and now, as the synchronous imports do.
    case inline
    /// Hand it back as an `upgradeCandidate` for the caller to run off the main actor.
    case deferred
    /// Don't try; the new text becomes its own edition.
    case skip
}

enum BrowserTextImportOutcome: Sendable {
    case records(Item, ListeningMap?, StructuredDocument?, persisted: Bool = false)
    case upgradeCandidate(StructuredUpgradeJob)
}

/// Everything the upgrade needs, and nothing of the engine's, so the plan can run on any thread. The store is
/// `Sendable` (SQLite serializes on its connection lock), and the rest is values.
struct StructuredUpgradeJob: Sendable {
    let repository: any (SessionRepository & StructuredDocumentRepository)
    let existing: Item
    let document: StructuredDocument

    func plan() throws -> Result<StructuredDocumentUpgrade, StructuredDocumentUpgrader.StaysBecause> {
        try StructuredDocumentUpgrader.plan(
            existing: existing,
            document: document,
            listeningMap: StructuredDocumentImport.listeningMap(for: document, title: existing.title, itemId: existing.id),
            repository: repository
        )
    }

    func apply(_ upgrade: StructuredDocumentUpgrade) throws {
        try repository.applyStructuredDocumentUpgrade(upgrade)
    }
}

/// The part of a browser-text import that reads and writes the store, kept apart from the engine so the whole of it
/// can run off the main actor (#2509). It holds the store and two values the engine reads at the start: which items
/// the listener has open, and whether playback is running. Nothing in it touches the engine.
struct BrowserTextImporter: Sendable {
    let repository: any SessionRepository
    /// The ids of the item and session the engine holds open. A held item is never rewritten in place.
    let openItemIds: Set<String>
    let isPlaybackActive: Bool
    /// The publisher recordings the engine holds, so a saved item never keeps one as its audio.
    let publisherPlayback: [String: PublisherAudioPlayback]
    /// When the listener asked for this import (a share, the Safari extension, a link, a tap), or nil for one they
    /// didn't (Following's "Add every new item"). An import the listener asked for that lands on an item already in the
    /// Library or in Recently Deleted marks it added again (#4178), so it shows as just added and not finished.
    var listenerAddedAt: Date? = nil
    /// The items a re-add leaves as they are: held by the engine with a session still going (`itemIdsStillListening`).
    var stillListeningItemIds: Set<String> = []

    func outcome(
        _ handoff: BrowserTextHandoff,
        structuredDocument: StructuredDocument? = nil,
        upgrade mode: StructuredUpgradeMode
    ) throws -> BrowserTextImportOutcome {
        try outcomeWithDraft(handoff, structuredDocument: structuredDocument, upgrade: mode).outcome
    }

    /// The outcome, and for a shared Markdown or text file what it is to the drafts already here (#5523): the same text
    /// again, the next draft of a document, or a document of its own. The caller saves `draft.link` with the item.
    func outcomeWithDraft(
        _ handoff: BrowserTextHandoff,
        structuredDocument: StructuredDocument? = nil,
        upgrade mode: StructuredUpgradeMode
    ) throws -> (outcome: BrowserTextImportOutcome, draft: DraftImportResult?) {
        // A site's "not found" page shared from Safari carries no HTTP status, only the error page's words (#5644).
        try MissingPageCheck.check(handoff)
        // Safari's own "Can't Open Page" error page, drawn for a link it couldn't load, isn't an article either (#5639).
        try BrowserErrorPageCheck.check(handoff)
        let fallbackTitle = cleanedBrowserTextTitle(handoff.source.title, url: handoff.source.url)
        let sourceExtension = URL(string: handoff.source.url)?.pathExtension.lowercased()
        // A v2 document only comes from a PDF, whatever its URL looks like
        // (https://arxiv.org/pdf/2607.28282v1 has no ".pdf").
        let isPDF = handoff.captureMode == .markdownFile && (sourceExtension == "pdf" || structuredDocument != nil)
        // A v2 PDF's canonical text is the document's; it isn't parsed as Markdown,
        // so every I13 range indexes Item.text exactly.
        let document = isPDF ? structuredDocument.flatMap { $0.text.isEmpty ? nil : $0 } : nil
        let rawText = (document?.text ?? handoff.text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawText.isEmpty else {
            // Said in words in the Import Inbox, never as a code (#6750).
            throw BrowserTextNothingToHear(captureMode: handoff.captureMode)
        }

        let parsedMarkdown: ParsedObsidianMarkdown?
        if document == nil, handoff.contentFormat == .markdown {
            parsedMarkdown = try? ObsidianMarkdownParser.parse(fileName: fallbackTitle, contents: rawText, fallbackTitle: fallbackTitle, sourceURL: handoff.source.url)
        } else {
            parsedMarkdown = nil
        }
        let title = parsedMarkdown?.title ?? fallbackTitle
        // The id keeps the title this importer gave before page titles stopped being read as file
        // names (#1059), so a page already in the Library is found again on re-import.
        let idTitle = parsedMarkdown.map { $0.titleIsFallback ? ObsidianMarkdownParser.fileNameTitle(fallbackTitle) : $0.title } ?? fallbackTitle
        // A front-matter title or a title heading beats the page title. Body sections do not.
        // Resolve the display title separately from the legacy title used for item identity (#885).
        let titleCameFromPage = document == nil && (parsedMarkdown?.titleIsFallback ?? true)
        let postTitle = titleCameFromPage
            ? BrowserTextTitle.postTitle(pageTitle: fallbackTitle, url: handoff.source.url)
            : nil
        let displayTitle = postTitle ?? title
        let text = document?.text ?? (parsedMarkdown?.text ?? rawText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw BrowserTextNothingToHear(captureMode: handoff.captureMode)
        }
        var itemId = handoff.itemId ?? browserTextItemId(title: idTitle, url: handoff.source.url)
        // The same PDF file again, given an edition of its own (the reader holds it, or its Margins couldn't move): the same
        // bytes are the same PDF (#6014), never a question about a new draft of itself (audit on #6483).
        var isEditionOfSameFile = false
        // A shared Markdown or text file is never written over (#5523). Its id ends with its text's digest, so the same
        // file shared twice is one item and a revised one is a new item; the draft rules then say which it is.
        // Only a file shared from the share sheet: a web address, or a PDF first read without its document, keeps the
        // id the PDF upgrade finds again (#556).
        let isSharedFile = handoff.itemId == nil && !isPDF
            && (handoff.captureMode == .markdownFile || handoff.captureMode == .plainTextFile)
            && handoff.source.url.hasPrefix(MarginPlacementCheck.sharedFilePrefix)
            && !handoff.source.url.lowercased().hasSuffix(".pdf")
        if isSharedFile { itemId += "-\(DraftMatch.shortDigest(text))" }
        // A web or share-sheet PDF's id is a slug of its title and address. When a better title is read from
        // the same PDF (#2062), re-importing it must still find the item it already made (#556).
        var matchedByAddress = false
        let isWebAddress = ["http", "https"].contains(URLComponents(string: handoff.source.url)?.scheme?.lowercased() ?? "")
        if handoff.itemId == nil, let document, let sameFile = try idOfItem(madeFrom: document, at: handoff.source.url, slugId: itemId) {
            itemId = sameFile // the very same file (#6001), whichever paper took the id its title and address give
        } else if handoff.itemId == nil, isPDF, try existingItem(id: itemId) == nil,
           let sameAddress = try existingPDFItemId(atHTTPSAddress: handoff.source.url) {
            itemId = sameAddress
            matchedByAddress = true
        }
        // #7148: a cut page whose address is already in the Library makes no second opening.
        if handoff.itemId == nil, !isPDF, handoff.captureMode == .readablePage, handoff.openingOnly == true,
           let again = try FreeOpening.addingAgain(cutText: text, existing: itemsAtPage(handoff.source.url)) {
            var kept: Item
            switch again {
            case .whole(let item), .longer(let item): kept = item
            case .opening(let item):
                kept = try markedCut(item)
            }
            if let listenerAddedAt, !stillListeningItemIds.contains(kept.id) {
                kept = ItemFinishedRule.addedAgain(kept, at: listenerAddedAt)
            }
            return (.records(kept, try repository.loadListeningMap(itemId: kept.id), nil),
                    DraftImportResult(outcome: .alreadyHere))
        }
        if handoff.itemId == nil, handoff.captureMode == .readablePage || isPDF {
            // A corrected extraction (or a new PDF extractor) must not move existing
            // Margin anchors. Retain the original edition and give changed text its
            // own identity.
            let existing = try existingItem(id: itemId)
            let samePDF = existing.flatMap { item in document.map { isSamePDF(item, $0, isWebAddress: isWebAddress) } } ?? true
            if let existing, existing.text != text || !samePDF ||
                (document.map({ (try? (repository as? any StructuredDocumentRepository)?.loadStructuredDocument(itemId: itemId))?.comparedOnReimport != $0.comparedOnReimport }) == true
                 && !(existing.text == text && openItemIds.contains(existing.id)
                      && !isPlaybackActive && existing.media?.sourceType != .generatedTTSPrerendered)) {
                // C1 M3 step 5: a PDF re-imported with a newer extraction moves the
                // existing item to it when every Margin and position lands on the same
                // words (I13 rule 1d). Otherwise it stays, and the new text becomes
                // its own edition as before. An item found only by its address may be a different PDF now
                // served there (a newsletter's "current.pdf"), so its text is never replaced in place. Neither is
                // another PDF's whose title and address only give the same id (#6001).
                if mode != .skip, samePDF, !matchedByAddress, let document, existing.deletedAt == nil, !openItemIds.contains(existing.id),
                   let store = repository as? any (SessionRepository & StructuredDocumentRepository) {
                    let job = StructuredUpgradeJob(repository: store, existing: existing, document: document)
                    if mode == .deferred { return (.upgradeCandidate(job), nil) }
                    if case .success(var upgrade)? = try? job.plan() {
                        if let listenerAddedAt { upgrade.item = ItemFinishedRule.addedAgain(upgrade.item, at: listenerAddedAt) } // #4178
                        do {
                            try job.apply(upgrade)
                            return (.records(upgrade.item, upgrade.listeningMap, document, persisted: true),
                                    DraftImportResult(outcome: .alreadyHere))
                        } catch StructuredDocumentUpgradeError.changedSincePlanned {}
                    }
                }
                // Unchanged text has nothing to move: unless the open reader is playing or holds
                // prerendered narration, the one row takes the new document below, which also
                // brings a deleted paper back and keeps imported Margins on a single item.
                let heldReader = openItemIds.contains(existing.id)
                if existing.text != text || heldReader || !samePDF {
                    itemId = try editionId(of: itemId, text: text, document: document, isWebAddress: isWebAddress)
                    isEditionOfSameFile = samePDF
                }
            }
            if var existing = try existingItem(id: itemId) {
                // Repair an old automatic title on re-import, retaining the item and its anchors.
                // Match both raw and legacy filename titles, even if the capture format changed.
                // A title the listener changed to something else remains theirs.
                if let postTitle, existing.title == fallbackTitle || existing.title == ObsidianMarkdownParser.fileNameTitle(fallbackTitle) {
                    existing.title = postTitle
                }
                existing.deletedAt = nil
                // The mark changes only on evidence: not checked never clears it (#7148).
                if let openingOnly = handoff.openingOnly {
                    if openingOnly { existing = try markedCut(existing) } else { existing.openingOnly = false }
                }
                // Asked for again: without this an article heard before came back finished, and the Library's default
                // view hid it while the app said "Added to Library" (#4178).
                // One the listener is still in is left as it is; it is on screen or in Now Playing already.
                if let listenerAddedAt, !stillListeningItemIds.contains(existing.id) {
                    existing = ItemFinishedRule.addedAgain(existing, at: listenerAddedAt)
                }
                // A PDF's row reused is the same file again, and the banner says so (#6970).
                return (.records(existing, try repository.loadListeningMap(itemId: itemId), document),
                        document.map { _ in DraftImportResult(outcome: .alreadyHere) })
            }
        }
        let mapPolicy: DeterministicListeningMapPolicy = isPDF ? .canonicalHeadings : .authoredSections
        let deterministicMap = document.map { StructuredDocumentImport.listeningMap(for: $0, title: title, itemId: itemId) }
            ?? parsedMarkdown?.deterministicListeningMap(
                itemId: itemId,
                policy: mapPolicy
            )
        let source = parsedMarkdown?.source ?? handoff.source.url
        var item = Item(
            id: itemId,
            title: displayTitle,
            mediaType: isPDF || sourceExtension == "pdf" ? "pdf" : "text",
            text: text,
            externalReference: source,
            status: deterministicMap == nil ? "needs_listening_map" : "ready",
            externalReferenceType: handoff.captureMode == .markdownFile || handoff.captureMode == .plainTextFile ? "file" : "url",
            createdAt: Date(),
            documentStructure: handoff.documentStructure
        )
        item.openingOnly = isPDF ? nil : handoff.openingOnly
        // Shared plain text (#6006) is matched like a shared file: its id is new each time, so only its words can say it
        // is a draft. A file PDF is matched too, and only ever asked about (`DraftMatch`).
        let isSharedText = handoff.captureMode == .plainTextFile && handoff.source.url.hasPrefix(SharedTextIntake.sourceURL)
        let isFilePDF = DraftMatch.takesPart(item) && item.mediaType == "pdf" && !isEditionOfSameFile
        if isSharedFile || isSharedText || isFilePDF {
            switch try DraftImportPlanner.plan(
                item, fileNameStem: DraftMatch.fileNameStem(handoff.source.url), repository: repository, document: document) {
            case .alreadyHere(var existing):
                // The same words as an item already here: it is reopened, brought back from Recently Deleted and marked
                // added again (#4178), and nothing new is made.
                existing.deletedAt = nil
                if let listenerAddedAt, !stillListeningItemIds.contains(existing.id) {
                    existing = ItemFinishedRule.addedAgain(existing, at: listenerAddedAt)
                }
                return (.records(existing, try repository.loadListeningMap(itemId: existing.id), nil),
                        DraftImportResult(outcome: .alreadyHere))
            case .add(let item, let draft):
                return (.records(item, deterministicMap, document), draft)
            }
        }
        // A row already saved under this id (a handoff naming its own id, a selection, an edition taken before) is
        // replaced, and its sessions are still filed under the id: asked for again, they no longer make it finished.
        if let listenerAddedAt, !stillListeningItemIds.contains(itemId), let replaced = try existingItem(id: itemId) {
            var item = ItemFinishedRule.addedAgain(item, at: listenerAddedAt) // #4178
            item.createdAt = replaced.createdAt ?? item.createdAt // the first-added date is kept, as on every re-add
            return (.records(item, deterministicMap, document), nil)
        }
        return (.records(item, deterministicMap, document), nil)
    }

    /// Whether `document` is the PDF `existing` holds, read again (#6001). A stored document that can't be read proves
    /// nothing, so then only the same text is the same PDF.
    private func isSamePDF(_ existing: Item, _ document: StructuredDocument, isWebAddress: Bool) -> Bool {
        guard let store = repository as? any StructuredDocumentRepository else { return existing.text == document.text }
        do {
            return PDFReimportIdentity.isSamePDF(
                existing: existing, existingDocument: try store.loadStructuredDocument(itemId: existing.id),
                document: document, isWebAddress: isWebAddress)
        } catch { return existing.text == document.text }
    }

    /// The item already made from exactly this file, by the hash its document recorded: the one under the id its title
    /// and address give, or one imported from the same address or under the same file name. A second paper with the first
    /// one's title is kept as an edition, and this is how it is found again after an extractor change (#556, #6001).
    private func idOfItem(madeFrom document: StructuredDocument, at address: String, slugId: String) throws -> String? {
        guard let hash = document.extraction.sourceSHA256, let store = repository as? any StructuredDocumentRepository else { return nil }
        var candidates = try itemsImported(from: address).filter { $0.id.hasPrefix("item-browser-") && $0.id != slugId }
        if let slug = try existingItem(id: slugId) { candidates.append(slug) }
        // A copy in the Library before one in Recently Deleted, then the title's own item, then one with this very text.
        func rank(_ item: Item) -> Int {
            (item.deletedAt == nil ? 0 : 4) + (item.id == slugId ? 0 : 2) + (item.text == document.text ? 0 : 1)
        }
        return candidates
            .filter { ((try? store.loadStructuredDocument(itemId: $0.id)) ?? nil)?.extraction.sourceSHA256 == hash }
            .min { lhs, rhs in
                if rank(lhs) != rank(rhs) { return rank(lhs) < rank(rhs) }
                let (l, r) = (lhs.createdAt ?? .distantFuture, rhs.createdAt ?? .distantFuture)
                return l != r ? l < r : lhs.id < rhs.id
            }?.id
    }

    /// The id a text takes when it can't share `itemId`'s row: the original's id and the text's digest, so the same
    /// text again is one edition. When another PDF already has that id (the same words in another file, or an edition
    /// since moved to a newer extraction), the file's hash goes into the digest too (#6001).
    private func editionId(of itemId: String, text: String, document: StructuredDocument?, isWebAddress: Bool) throws -> String {
        let original = itemId.replacingOccurrences(of: Self.editionSuffix, with: "", options: .regularExpression)
        func id(_ digested: String) -> String {
            "\(original)-edition-" + SHA256.hash(data: Data(digested.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        var digested = text
        while let document, let taken = try existingItem(id: id(digested)),
              taken.text != text || !isSamePDF(taken, document, isWebAddress: isWebAddress) {
            digested += "\n" + (document.extraction.sourceSHA256 ?? "")
        }
        return id(digested)
    }

    private static let editionSuffix = #"-edition-[0-9a-f]{64}$"#

    /// The items that are the page at `address`, however either address was saved.
    /// The item marked cut; a recording it lets go of no longer counts as ready offline (#7148).
    private func markedCut(_ item: Item) throws -> Item {
        let marked = FreeOpening.markingCut(item)
        if item.media != nil, marked.media == nil, let store = repository as? any PreparedAudioRepository {
            try PreparedNarrationFallback.markPreparedAudioForRepreparation(itemId: item.id, repository: store)
        }
        return marked
    }

    private func itemsAtPage(_ address: String) throws -> [Item] {
        try repository.listItems(includeDeleted: false).filter {
            FriendEndTasters.ItemAddresses(reference: $0.externalReference, sourceURL: nil).isPage(address)
        }
    }

    private func itemsImported(from address: String) throws -> [Item] {
        if let lookup = repository as? any ItemAddressLookup { return try lookup.listItems(withExternalReference: address) }
        return try repository.listItems(includeDeleted: true).filter { $0.externalReference == address }
    }

    /// The id of the PDF already imported from this https address. A listener's own copy comes before one in Recently
    /// Deleted, and the oldest before a newer one. A later edition has `-edition-` and a SHA-256 at the end of its id;
    /// editions are made from the original, never from each other, so only an original is a match.
    private func existingPDFItemId(atHTTPSAddress address: String) throws -> String? {
        guard URLComponents(string: address)?.scheme?.lowercased() == "https" else { return nil }
        return try itemsImported(from: address)
            .filter { $0.mediaType == "pdf" && $0.id.hasPrefix("item-browser-") && $0.id.range(of: Self.editionSuffix, options: .regularExpression) == nil }
            .min { lhs, rhs in
                if (lhs.deletedAt == nil) != (rhs.deletedAt == nil) { return lhs.deletedAt == nil }
                let (l, r) = (lhs.createdAt ?? .distantFuture, rhs.createdAt ?? .distantFuture)
                return l != r ? l < r : lhs.id < rhs.id
            }?.id
    }

    private func existingItem(id: String) throws -> Item? {
        do { return try repository.loadItem(id: id) }
        catch SessionKitError.missingFixture(let key) where key == "item:\(id)" || key == id { return nil }
    }

    private func cleanedBrowserTextTitle(_ title: String, url: String) -> String {
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty {
            return cleaned
        }
        guard let host = URLComponents(string: url)?.host, !host.isEmpty else {
            return "Browser Text"
        }
        return host
    }

    private func browserTextItemId(title: String, url: String) -> String {
        let base = [title, url].joined(separator: "-").lowercased()
        let allowed = CharacterSet.alphanumerics
        let slug = base.unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : "-"
        }
        let collapsed = String(slug).split(separator: "-").joined(separator: "-")
        return "item-browser-\(collapsed.prefix(48))"
    }

    /// The outcome, and, when it is records (not an upgrade for the caller to run), their writes: read and write in
    /// one step, so what was read is what the write replaces.
    func outcomeAndPersist(
        _ handoff: BrowserTextHandoff, structuredDocument: StructuredDocument?, upgrade mode: StructuredUpgradeMode
    ) throws -> BrowserTextImportOutcome {
        try outcomeAndPersistWithDraft(handoff, structuredDocument: structuredDocument, upgrade: mode).outcome
    }

    func outcomeAndPersistWithDraft(
        _ handoff: BrowserTextHandoff, structuredDocument: StructuredDocument?, upgrade mode: StructuredUpgradeMode
    ) throws -> (outcome: BrowserTextImportOutcome, draft: DraftImportResult?) {
        let result = try outcomeWithDraft(handoff, structuredDocument: structuredDocument, upgrade: mode)
        if case .records(let item, let map, let document, _) = result.outcome {
            try persist(item, map: map, document: document)
            try saveDraftLink(result.draft)
            saveSourceElements(for: handoff, item: item)
        }
        return result
    }

    /// The link a revised draft or an asked one writes, after its item (#5523).
    func saveDraftLink(_ draft: DraftImportResult?) throws {
        guard let link = draft?.link, let store = repository as? any DraftLinkRepository else { return }
        try store.saveDraftLink(link)
    }

    /// The three writes of an import, in the order the engine always made them. The item is saved as the Library
    /// stores it: never with the publisher's recording as its audio.
    func persist(_ item: Item, map: ListeningMap?, document: StructuredDocument?) throws {
        try repository.saveItem(publisherPlayback[item.id]?.stored(item) ?? item)
        if let map { try repository.saveListeningMap(map) }
        guard let document, let store = repository as? any StructuredDocumentRepository else { return }
        if let store = store as? any (SessionRepository & StructuredDocumentRepository) {
            try PreparedAudioEnqueue.saveStructuredDocument(document, itemId: item.id, repository: store)
        } else { try store.saveStructuredDocument(document, itemId: item.id) }
    }

    /// The pictures, embeds, links and tables of a web page, kept beside the item for Timeline (#2032). Best effort: an
    /// import never fails because of them. They are read from the same Markdown as the text, and kept only when that
    /// gives exactly the item's text, so every offset indexes it. A record from an earlier import is always
    /// refreshed, even by a page that has no elements left, so a removed picture's
    /// row cannot outlive the picture.
    func saveSourceElements(for handoff: BrowserTextHandoff, item: Item) {
        guard let store = repository as? any SourceElementsRepository else { return }
        let existing = (try? store.loadSourceElements(itemId: item.id)) ?? nil
        guard let record = Self.sourceElements(for: handoff, item: item, hasEarlierRecord: existing != nil) else { return }
        try? store.saveSourceElements(record, itemId: item.id)
    }

    static func sourceElements(for handoff: BrowserTextHandoff, item: Item, hasEarlierRecord: Bool = false) -> SourceElementsRecord? {
        guard handoff.captureMode == .readablePage, handoff.contentFormat == .markdown,
              item.mediaType == "text", let text = item.text,
              hasEarlierRecord || SourceElementCapture.capturesElements(sourceURL: handoff.source.url),
              let parsed = try? ObsidianMarkdownParser.parse(
                fileName: item.title, contents: handoff.text, fallbackTitle: item.title, sourceURL: handoff.source.url),
              parsed.text == text.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }
        return SourceElementsRecord(text: text, elements: parsed.elements)
    }
}
