#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// What became of an imported file, for the banner the listener reads after it (#5523).
public enum ImportOutcome: Equatable, Sendable {
    /// A document the Library didn't have.
    case added
    /// The next draft of a document already here: "Added draft 2 of …". `previousItemId` is the draft it follows, for
    /// Keep separate.
    case newDraft(number: Int, previousItemId: String)
    /// The same words as an item already here, which was reopened (and brought back from Recently Deleted).
    case alreadyHere
    /// The title of a document already here, but mostly new words: added as its own document, and asked about.
    case asked(otherItemId: String, otherAddedAt: Date?)
    /// Another name, but most of the words of a document already here (a paste, a renamed file, a PDF): added as its own
    /// document, and asked about (#6006). Never linked silently.
    case askedSimilar(otherItemId: String, otherTitle: String)
}

/// What a file import does about drafts, and the link it writes.
public struct DraftImportResult: Equatable, Sendable {
    public var outcome: ImportOutcome
    public var link: DraftLink?

    public init(outcome: ImportOutcome, link: DraftLink? = nil) {
        self.outcome = outcome
        self.link = link
    }
}

/// An item a file import may be a draft of, or the same text as.
public struct DraftCandidate: Sendable {
    public var id: String
    public var title: String
    public var fileNameStem: String?
    public var text: String
    public var createdAt: Date?
    public var isDeleted: Bool
    /// A PDF is only ever asked about: never linked by the rules and never reopened for its words alone (#6006, #6014:
    /// other bytes are another PDF, even with the same words).
    public var isPDF: Bool

    public init(
        id: String, title: String, fileNameStem: String?, text: String, createdAt: Date?, isDeleted: Bool, isPDF: Bool = false
    ) {
        self.id = id
        self.title = title
        self.fileNameStem = fileNameStem
        self.text = text
        self.createdAt = createdAt
        self.isDeleted = isDeleted
        self.isPDF = isPDF
    }

    /// A file-imported text item, or nil for any other kind: only those take part in draft matching.
    public init?(_ item: Item) {
        guard DraftMatch.takesPart(item), let text = item.text else { return nil }
        self.init(
            id: item.id, title: item.title, fileNameStem: DraftMatch.fileNameStem(item.externalReference), text: text,
            createdAt: item.createdAt, isDeleted: item.deletedAt != nil, isPDF: item.mediaType == "pdf")
    }
}

/// The rules that tell a revised draft from the same file again and from a different document (#5523). Pure.
///
/// - **Already here:** the new text folds (`TextFolding`) to the same words as a file-imported text item, live or in
///   Recently Deleted. Nothing new is made.
/// - **Candidates:** file-imported text items that are the newest draft of their document and whose title or file name
///   matches the new one's, folded the same way.
/// - **New draft:** the best candidate shares at least `linkThreshold` of its five-word runs with the new text.
/// - **Ask:** a candidate matched by name, but with mostly new words. The new text is its own document, asked about.
/// - **Separate:** no candidate.
public enum DraftMatch {
    /// The share of the earlier draft's five-word runs the new text must keep to count as its next draft. Below it the
    /// app asks; it never guesses.
    public static let linkThreshold = 0.20
    /// With no title or file name in common, the share of an earlier draft's five-word runs the new text must keep for the
    /// app to ask whether it is that document's next draft (#6006). It never links on words alone.
    public static let askOnWordsThreshold = 0.50
    static let shingleLength = 5

    public enum Decision: Equatable, Sendable {
        case alreadyHere(itemId: String)
        case newDraft(of: String)
        case ask(about: String)
        /// No name in common, but most of the words (#6006).
        case askSimilar(about: String)
        case separate
    }

    /// Items that take part in drafts: text and PDFs imported from a file (share sheet, Files, Open In, Quick Folder),
    /// shared plain text, and text pasted into the app (#6006). Never web pages, podcasts or transcripts.
    public static func takesPart(_ item: some LibraryItemFields) -> Bool {
        takesPart(referenceType: item.externalReferenceType, mediaType: item.mediaType, reference: item.externalReference)
    }

    /// The one rule (Design rule 1, #6006), for an item and for a Library row alike: text from a file or the share sheet,
    /// a PDF from Files or the share sheet, and text pasted in the app. Never a web page, a PDF fetched from the web (filed
    /// as "file" too), a podcast, or a live session's transcript (filed as "manual" text too).
    public static func takesPart(referenceType: String?, mediaType: String, reference: String?) -> Bool {
        switch (referenceType, mediaType) {
        case ("file", "text"): return true
        case ("file", "pdf"): return !isWebAddress(reference)
        case ("manual", "text"): return reference == manualPasteReference
        default: return false
        }
    }

    /// The reference text pasted in the app is saved with (`Gate1AppModel+FileImport.swift`).
    public static let manualPasteReference = "manual-import"

    /// An http or https address: a page or file fetched from the web.
    public static func isWebAddress(_ reference: String?) -> Bool {
        guard let reference = reference?.lowercased() else { return false }
        return reference.hasPrefix("http://") || reference.hasPrefix("https://")
    }

    public static func decide(
        text: String, title: String, fileNameStem: String?, candidates: [DraftCandidate], chains: DraftChains,
        isPDF: Bool = false
    ) -> Decision {
        let folded = TextFolding.folded(text)
        guard !folded.isEmpty else { return .separate }
        // A live copy is reopened before one in Recently Deleted, and the oldest before a newer one. A PDF is never
        // reopened for its words: its own file decides that (#6014).
        let same = (isPDF ? [] : candidates.filter { !$0.isPDF && TextFolding.folded($0.text) == folded }).min { lhs, rhs in
            if lhs.isDeleted != rhs.isDeleted { return !lhs.isDeleted }
            let (l, r) = (lhs.createdAt ?? .distantPast, rhs.createdAt ?? .distantPast)
            return l != r ? l < r : lhs.id < rhs.id
        }
        if let same { return .alreadyHere(itemId: same.id) }

        let names = Set([title, fileNameStem].compactMap { $0 }.map(TextFolding.folded).filter { !$0.isEmpty })
        let named = candidates.filter { candidate in
            chains.isNewestDraft(candidate.id)
                && !names.isDisjoint(with: [candidate.title, candidate.fileNameStem].compactMap { $0 }.map(TextFolding.folded))
        }
        let incoming = shingles(ofFolded: folded)
        guard !named.isEmpty else {
            // No name in common: ask only when most of a document's words are here (#6006).
            // A draft that grew keeps all of its earlier words, so length is no test: asking costs a tap, never a link.
            let live = candidates.filter { !$0.isDeleted && chains.isNewestDraft($0.id) }
            guard let best = best(live.map { ($0, similarity(of: $0.text, to: incoming)) }), best.1 >= askOnWordsThreshold
            else { return .separate }
            return .askSimilar(about: best.0.id)
        }
        let best = best(named.map { ($0, similarity(of: $0.text, to: incoming)) })!
        // A PDF is asked about, never linked by the rules (#6006).
        if isPDF || best.0.isPDF { return .ask(about: best.0.id) }
        return best.1 >= linkThreshold ? .newDraft(of: best.0.id) : .ask(about: best.0.id)
    }

    /// The most similar candidate; on a tie, the newest.
    private static func best(_ scored: [(DraftCandidate, Double)]) -> (DraftCandidate, Double)? {
        scored.max { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 < rhs.1 }
            return (lhs.0.createdAt ?? .distantPast) < (rhs.0.createdAt ?? .distantPast)
        }
    }

    /// The share of `earlier`'s five-word runs found in the new text's runs, 0...1. Linear in the texts' length.
    public static func similarity(of earlier: String, to incoming: Set<Int>) -> Double {
        let runs = shingles(ofFolded: TextFolding.folded(earlier))
        guard !runs.isEmpty else { return 0 }
        return Double(runs.intersection(incoming).count) / Double(runs.count)
    }

    public static func similarity(of earlier: String, to incoming: String) -> Double {
        similarity(of: earlier, to: shingles(ofFolded: TextFolding.folded(incoming)))
    }

    /// The runs of five words in a folded text, each kept as one hash. A text under five words is one run.
    static func shingles(ofFolded folded: String) -> Set<Int> {
        let words = folded.split(separator: " ").map { $0.hashValue }
        guard !words.isEmpty else { return [] }
        guard words.count >= shingleLength else {
            var hasher = Hasher()
            words.forEach { hasher.combine($0) }
            return [hasher.finalize()]
        }
        var runs = Set<Int>(minimumCapacity: words.count)
        for start in 0...(words.count - shingleLength) {
            var hasher = Hasher()
            for index in start..<(start + shingleLength) { hasher.combine(words[index]) }
            runs.insert(hasher.finalize())
        }
        return runs
    }

    /// The file's name without its extension: from `shared-file://share-sheet/<name>` or a plain file name. Nil for a
    /// web address or a front matter `source:` that isn't a file name.
    public static func fileNameStem(_ reference: String?) -> String? {
        guard let reference, !reference.isEmpty else { return nil }
        let prefix = "shared-file://share-sheet/"
        let name: String
        if reference.hasPrefix(prefix) {
            name = String(reference.dropFirst(prefix.count))
        } else if reference.contains("://") || reference.contains("/") {
            return nil
        } else {
            name = reference
        }
        let decoded = name.removingPercentEncoding ?? name
        let stem = (decoded as NSString).deletingPathExtension
        return stem.isEmpty ? nil : stem
    }

    /// The first 12 hex characters of the text's SHA-256: a share-sheet file's id ends with it, so the same text shared
    /// twice is one item and a changed text is a new one.
    public static func shortDigest(_ text: String) -> String {
        String(SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined().prefix(12))
    }
}

/// Where the draft matcher reads its candidates: the file-imported text items, Recently Deleted included, with their
/// text. The SQLite store reads them without decoding the rest of the Library.
public protocol FileTextItemLookup {
    func listFileTextItems() throws -> [Item]
}

/// The whole decision for one imported file, read from the store (#5523): which item it becomes, and the link it writes.
public enum DraftImportPlanner {
    public enum Plan: Sendable {
        /// The text is already here: reopen this item.
        case alreadyHere(Item)
        /// Save `item` (with the id the caller gave it) and, when there is one, `link`.
        case add(Item, DraftImportResult)
    }

    public static func plan(
        _ incoming: Item, fileNameStem: String?, repository: any SessionRepository, at: Date = Date(),
        excluding: String? = nil, document: StructuredDocument? = nil
    ) throws -> Plan {
        guard let text = incoming.text else { return .add(incoming, DraftImportResult(outcome: .added)) }
        let items = try fileTextItems(repository)
        // The same PDF file again is reopened, whatever its words are to the draft rules (#6970).
        if incoming.mediaType == "pdf", let document,
           let existing = samePDF(as: incoming, fileNameStem: fileNameStem, document: document,
                                  among: items.filter { $0.id != excluding }, repository: repository) {
            return .alreadyHere(existing)
        }
        let links = try (repository as? any DraftLinkRepository)?.loadDraftLinks() ?? []
        let chains = DraftChains(links: links, items: items)
        // An item already saved under the incoming id has the very same text (the id ends with its digest): it is the
        // same file again, and is reopened like any other copy of the same words.
        let candidates = items.compactMap(DraftCandidate.init)
        switch DraftMatch.decide(
            text: text, title: incoming.title, fileNameStem: fileNameStem,
            candidates: candidates.filter { $0.id != excluding }, chains: chains, isPDF: incoming.mediaType == "pdf"
        ) {
        case .alreadyHere(let id):
            guard let existing = items.first(where: { $0.id == id }) else { return .add(incoming, DraftImportResult(outcome: .added)) }
            return .alreadyHere(existing)
        case .newDraft(let previous):
            let link = DraftLinkEdit.link(incoming.id, to: previous, links: links, at: at)
            let decided = DraftLink(
                itemId: link.itemId, previousItemId: link.previousItemId, state: .linked, decidedBy: .match, at: at,
                earlierItemIds: link.earlierItemIds)
            let number = (chains.drafts(of: previous).count) + 1
            return .add(incoming, DraftImportResult(outcome: .newDraft(number: number, previousItemId: previous), link: decided))
        case .ask(let other):
            let link = DraftLink(itemId: incoming.id, previousItemId: other, state: .asked, decidedBy: .match, at: at)
            let otherAddedAt = items.first { $0.id == other }?.createdAt
            return .add(incoming, DraftImportResult(outcome: .asked(otherItemId: other, otherAddedAt: otherAddedAt), link: link))
        case .askSimilar(let other):
            let link = DraftLink(itemId: incoming.id, previousItemId: other, state: .asked, decidedBy: .match, at: at,
                                 reason: .similarWords)
            let otherTitle = items.first { $0.id == other }?.title ?? ""
            return .add(incoming, DraftImportResult(outcome: .askedSimilar(otherItemId: other, otherTitle: otherTitle), link: link))
        case .separate:
            return .add(incoming, DraftImportResult(outcome: .added))
        }
    }

    /// The file-imported PDF that already holds this very file (`PDFReimportIdentity`): a live one before one in Recently
    /// Deleted, then the oldest. Only a PDF with the same text, title or file name has its document read.
    private static func samePDF(
        as incoming: Item, fileNameStem: String?, document: StructuredDocument, among items: [Item],
        repository: any SessionRepository
    ) -> Item? {
        guard let store = repository as? any StructuredDocumentRepository else { return nil }
        return items
            .filter { item in
                item.mediaType == "pdf" && (item.text == incoming.text || item.title == incoming.title
                    || (fileNameStem != nil && DraftMatch.fileNameStem(item.externalReference) == fileNameStem))
            }
            .sorted { lhs, rhs in
                if (lhs.deletedAt == nil) != (rhs.deletedAt == nil) { return lhs.deletedAt == nil }
                let (l, r) = (lhs.createdAt ?? .distantFuture, rhs.createdAt ?? .distantFuture)
                return l != r ? l < r : lhs.id < rhs.id
            }
            .first { item in
                // A stored document that can't be read proves nothing: the file is added.
                do {
                    return PDFReimportIdentity.isSamePDF(
                        existing: item, existingDocument: try store.loadStructuredDocument(itemId: item.id),
                        document: document, isWebAddress: false)
                } catch { return false }
            }
    }

    static func fileTextItems(_ repository: any SessionRepository) throws -> [Item] {
        if let lookup = repository as? any FileTextItemLookup { return try lookup.listFileTextItems() }
        return try repository.listItems(includeDeleted: true).filter(DraftMatch.takesPart)
    }
}
