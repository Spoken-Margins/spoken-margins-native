import Foundation
import SessionKit

// #4342: everything the Zotero page, Skipped, the Notes & Files row and the first-send dialog say, worked out from the
// ledger and the last pass, so the words are host-tested and the screens only draw them.

/// What the Zotero page shows. The first that applies wins.
public enum ZoteroPageState: Equatable, Sendable {
    /// No key, or no user ID.
    case notConnected
    /// The key's access isn't known yet (a key kept from before #4342): one quiet key check.
    case checking
    /// The key lacks library, notes or write access. Nothing is sent.
    case readOnly
    /// Zotero refused this key (403). Sending is paused until a key that works is saved.
    case refused
    /// The switch and its caption.
    case sending

    /// - Parameters:
    ///   - keyDigest: SHA-256 of the stored key (`ListeningEdition.digest`), nil when there is no key.
    ///   - refusedKeyDigest: the digest of the key Zotero last refused, nil when none was.
    public static func resolve(
        keyDigest: String?, userID: Int?, access: ZoteroKeyAccess?, refusedKeyDigest: String?
    ) -> ZoteroPageState {
        guard let keyDigest, let userID, userID > 0 else { return .notConnected }
        guard let access else { return .checking }
        guard access.canSendNotes else { return .readOnly }
        if keyDigest == refusedKeyDigest { return .refused }
        return .sending
    }
}

/// The caption under "Send Margins to Zotero".
public enum ZoteroCaption: Equatable, Sendable {
    case none
    /// "Off · 12 notes stay in Zotero"
    case off(notes: Int)
    /// "Can't start: the record of sent notes couldn't be read"
    case ledgerUnreadable
    /// "Sending · 1 of 12", with a spinner.
    case sending(done: Int, total: Int)
    /// "Zotero error (HTTP 503) · trying again soon"
    case httpError(Int)
    /// A reply the app couldn't read: "Zotero error · trying again soon"
    case unreadableReply
    /// "Zotero didn't take 2 notes · trying again soon"
    case notesRefused(Int)
    /// "Zotero asked to slow down · trying again soon"
    case slowDown
    /// "Offline · 2 waiting", or "Offline", with `wifi.slash`.
    case offline(waiting: Int)
    /// "12 notes on 4 papers · sent 10:42"
    case sent(notes: Int, papers: Int, at: Date)
    /// "12 notes on 4 papers · checked 10:43"
    case checked(notes: Int, papers: Int, at: Date)

    /// Drawn in `warningText` with a leading triangle.
    public var isFailure: Bool {
        switch self {
        case .ledgerUnreadable, .httpError, .unreadableReply, .notesRefused: return true
        default: return false
        }
    }

    public var showsProgress: Bool { if case .sending = self { return true } else { return false } }
    public var showsOfflineGlyph: Bool { if case .offline = self { return true } else { return false } }

    /// The words, or nil for `.none`. Times use `formatTime`, by default `Date.formatted(date: .omitted, time: .shortened)`
    /// as `ReadwiseHighlightSync` does.
    public func text(formatTime: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }) -> String? {
        switch self {
        case .none: return nil
        case .off(let notes): return "Off \u{00B7} \(ZoteroWords.notes(notes)) \(notes == 1 ? "stays" : "stay") in Zotero"
        case .ledgerUnreadable: return "Can\u{2019}t start: the record of sent notes couldn\u{2019}t be read"
        case .sending(let done, let total): return "Sending \u{00B7} \(done) of \(total)"
        case .httpError(let code): return "Zotero error (HTTP \(code)) \u{00B7} trying again soon"
        case .unreadableReply: return "Zotero error \u{00B7} trying again soon"
        case .notesRefused(let count): return "Zotero didn\u{2019}t take \(ZoteroWords.notes(count)) \u{00B7} trying again soon"
        case .slowDown: return "Zotero asked to slow down \u{00B7} trying again soon"
        case .offline(let waiting): return waiting > 0 ? "Offline \u{00B7} \(waiting) waiting" : "Offline"
        case .sent(let notes, let papers, let at):
            return "\(ZoteroWords.notesOnPapers(notes: notes, papers: papers)) \u{00B7} sent \(formatTime(at))"
        case .checked(let notes, let papers, let at):
            return "\(ZoteroWords.notesOnPapers(notes: notes, papers: papers)) \u{00B7} checked \(formatTime(at))"
        }
    }
}

/// A row on Skipped.
public struct ZoteroSkippedRow: Equatable, Identifiable, Sendable {
    public enum Action: Equatable, Sendable {
        /// "Open ↗": the paper's page (doi.org or arxiv.org), to save it to Zotero.
        case open(URL)
        /// "Add DOI".
        case addDOI
    }

    public var itemId: String
    public var title: String
    public var caption: String
    public var action: Action?
    public var id: String { itemId }
}

/// Skipped's sections and the counts on the skipped row.
public struct ZoteroSkipped: Equatable, Sendable {
    public var notInMyLibrary: [ZoteroSkippedRow] = []
    public var severalEntries: [ZoteroSkippedRow] = []
    public var noDOI: [ZoteroSkippedRow] = []
    public var refused: [ZoteroSkippedRow] = []
    /// Notes the listener edited in Zotero ("Left as they are").
    public var editedInZotero = 0
    /// Notes whose Margin was deleted.
    public var onDeletedMargins = 0

    /// Empty: the app builds one when no pass has reported yet (`ZoteroNoteSync.State.skipped`). The memberwise init is
    /// internal, so the app failed to compile (ZoteroNoteSync.swift:37, queue run 48469732880).
    public init() {}

    public var paperCount: Int { notInMyLibrary.count + severalEntries.count + noDOI.count + refused.count }
    public var isEmpty: Bool { paperCount == 0 && editedInZotero == 0 && onDeletedMargins == 0 }

    /// The paper reasons, non-zero, in the caption's order: (count, phrase).
    private var paperReasons: [(Int, String)] {
        [
            (notInMyLibrary.count, "\(notInMyLibrary.count) not in My Library"),
            (severalEntries.count, "\(severalEntries.count) with more than one entry"),
            (noDOI.count, noDOI.count == 1 ? "1 has no DOI" : "\(noDOI.count) have no DOI"),
            (refused.count, "\(refused.count) refused by Zotero"),
        ].filter { $0.0 > 0 }
    }

    /// The note counts, non-zero, in the caption's order.
    private var noteReasons: [(Int, String)] {
        [
            (editedInZotero, editedInZotero == 1 ? "1 note left as it is" : "\(editedInZotero) notes left as they are"),
            (onDeletedMargins, onDeletedMargins == 1 ? "1 note on a deleted Margin" : "\(onDeletedMargins) notes on deleted Margins"),
        ].filter { $0.0 > 0 }
    }

    private var counts: [(Int, String)] { paperReasons + noteReasons }

    /// "3 papers skipped"; with no skipped papers, the first non-zero note count ("1 note left as it is"). Nil when
    /// nothing is skipped, and the row is hidden.
    public var title: String? {
        if paperCount > 0 { return paperCount == 1 ? "1 paper skipped" : "\(paperCount) papers skipped" }
        return counts.first?.1
    }

    /// The non-zero counts joined with " · ". When the title is a note count, that count isn't repeated here.
    public var caption: String {
        let parts = counts.map(\.1)
        return (paperCount > 0 ? parts : Array(parts.dropFirst())).joined(separator: " \u{00B7} ")
    }

    /// The largest reason a paper was skipped, for Notes & Files: "2 not in My Library". Ties go to the caption's order.
    public var largestReason: String? {
        let reasons = paperReasons
        guard let top = reasons.map(\.0).max() else { return nil }
        return reasons.first { $0.0 == top }?.1
    }
}

/// The preview under the switch: the paper whose newest sent note is the newest of all.
public struct ZoteroPreview: Equatable, Sendable {
    public var itemId: String
    public var title: String
    /// "Cryan & Dinan · 2019 · 4 notes"; parts not known are left out.
    public var metaLine: String
    public var noteCount: Int
    public var page: Int?
    public var words: String

    /// "P. 14"; nil with no page.
    public var pageLabel: String? { page.map { "P. \($0)" } }

    /// "Newest in Zotero: <title>, 4 notes. Page 14: <words>"
    public var accessibilityLabel: String {
        let margin = page.map { "Page \($0): \(words)" } ?? words
        return "Newest in Zotero: \(title), \(ZoteroWords.notes(noteCount)). \(margin)"
    }

    /// The faint preview when nothing is on any paper.
    public static let emptyTitle = "Your next paper"
    public static let emptyMetaLine = "A PDF with a DOI"
    public static let emptyPageLabel = "P. 3"
    public static let emptyWords = "Your Margin, as a note on it"
    public static let emptyAccessibilityLabel = "No Margins on papers yet."
}

/// The first-send question, asked once per account.
public struct ZoteroFirstSend: Equatable, Sendable {
    public var margins: Int
    public var papers: Int

    /// Gathered Margins and their papers, skipped papers included.
    public init(gathering: ZoteroGathering) {
        margins = gathering.margins.count
        papers = Set(gathering.margins.map(\.itemId)).count
    }

    /// Asked when this account has never been sent to, the question hasn't been answered, and Margins sit on papers.
    public static func isNeeded(account: ZoteroLedgerAccount, gathering: ZoteroGathering) -> Bool {
        decision(account: account, gathering: gathering) == .ask
    }

    /// What a pass does about the question.
    public enum Decision: Equatable, Sendable {
        /// Already answered or already sent to: send.
        case send
        /// Never answered and Margins sit on papers: ask before sending anything.
        case ask
        /// Never answered and nothing to send: settled with no dialog for as long as the switch stays on, so a Margin
        /// added meanwhile is sent by the loop instead of raising the question away from the switch (audit on 0b2ddba,
        /// #4342). The app keeps that settle beside the switch and drops it when the switch turns off or the key goes,
        /// never in the ledger, so a later turn-on with Margins waiting asks again (audit on 7be33ef).
        case settleWithoutAsking
    }

    /// `settledWhileOn`: an earlier empty pass settled the question and the switch has stayed on since.
    public static func decision(
        account: ZoteroLedgerAccount, gathering: ZoteroGathering, settledWhileOn: Bool = false
    ) -> Decision {
        if account.firstSendAnswered || account.hasEverSent || settledWhileOn { return .send }
        return gathering.margins.isEmpty ? .settleWithoutAsking : .ask
    }

    /// "Send 214 Margins to 38 papers in Zotero?"
    public var title: String {
        "Send \(ZoteroWords.margins(margins)) to \(papers == 1 ? "1 paper" : "\(papers) papers") in Zotero?"
    }

    public static let message = "They stay in Zotero if you turn this off."
    /// "Send 214 Margins"
    public var sendButton: String { "Send \(ZoteroWords.margins(margins))" }
}

/// Where the screens account for one note.
public enum ZoteroNoteShown: Equatable, Sendable {
    /// In `noteCount` (and, edited there, in Skipped's "Left as they are").
    case counted
    /// In `waitingCount`: its paper has an entry, or its search hasn't finished, and a pass writes or reads it.
    case waiting
    /// On a paper in this Skipped section.
    case skippedPaper(ZoteroSkipReason)
    /// The listener deleted it in Zotero: never recreated, and not counted.
    case deletedByListener
}

/// The ledger, read for the screens.
public struct ZoteroSyncReport: Equatable, Sendable {
    public var account: ZoteroLedgerAccount

    public init(account: ZoteroLedgerAccount) { self.account = account }

    private var liveNotes: [ZoteroNoteRecord] { account.notes.values.filter(\.isInZotero) }

    /// Notes in Zotero: those sent plus those edited there.
    public var noteCount: Int { liveNotes.count }
    /// The distinct papers holding those notes.
    public var paperCount: Int { Set(liveNotes.map(\.itemId)).count }

    /// Where a note is accounted for. Exhaustive over `ZoteroNoteState`, so a new state can't be added without deciding
    /// where the listener sees it; `ZoteroNoteSyncPass` revisits every `waiting` note (`isDue`, `creatable`).
    public func shown(_ note: ZoteroNoteRecord) -> ZoteroNoteShown {
        switch note.state {
        case .sent, .changedInZotero: return .counted
        case .deletedInZotero: return .deletedByListener
        case .pending, .needsCheck:
            if let skip = account.papers[note.itemId]?.skip { return .skippedPaper(skip) }
            return .waiting
        }
    }

    /// Notes not yet sent (or read again) on papers that aren't skipped, and sent notes whose Margin changed:
    /// "Offline · 2 waiting".
    public var waitingCount: Int {
        account.notes.values.filter { note in
            note.needsUpdate || (note.marginGone != true && account.papers[note.itemId] != nil && shown(note) == .waiting)
        }.count
    }

    /// No Margin with words sits on any paper or PDF.
    public var nothingOnAnyPaper: Bool {
        !account.notes.values.contains { $0.marginGone != true && $0.state != .deletedInZotero }
    }

    /// Every paper with Margins is skipped and none has a note.
    public var everyPaperSkipped: Bool {
        let withMargins = Set(account.notes.values.filter { $0.marginGone != true }.map(\.itemId))
        return !withMargins.isEmpty && noteCount == 0 && withMargins.allSatisfy { account.papers[$0]?.skip != nil }
    }

    /// The caption, in the Design's order (first that applies wins).
    /// - Parameters:
    ///   - enabled: the switch.
    ///   - ledgerRead: false until the first ledger read finished: the caption is then empty.
    ///   - ledgerUnreadable: the ledger file couldn't be read.
    ///   - sending: the running pass's progress, nil when no pass is creating or updating notes.
    ///   - lastOutcome: the last pass's outcome, nil before the first.
    public static func caption(
        enabled: Bool, report: ZoteroSyncReport?, ledgerUnreadable: Bool,
        sending: ZoteroPassProgress?, lastOutcome: ZoteroPassOutcome?
    ) -> ZoteroCaption {
        if !enabled {
            guard let report, report.noteCount > 0 else { return .none }
            return .off(notes: report.noteCount)
        }
        if ledgerUnreadable { return .ledgerUnreadable }
        guard let report else { return .none }
        if let sending, sending.total > 0 { return .sending(done: sending.done, total: sending.total) }
        switch lastOutcome?.stop {
        case .http(let code): return .httpError(code)
        case .unreadableReply: return .unreadableReply
        default: break
        }
        if let refused = lastOutcome?.refusedNotes, refused > 0 { return .notesRefused(refused) }
        switch lastOutcome?.stop {
        case .rateLimited, .backoff: return .slowDown
        case .offline: return .offline(waiting: report.waitingCount)
        default: break
        }
        if report.nothingOnAnyPaper || report.everyPaperSkipped || report.noteCount == 0 { return .none }
        if lastOutcome?.sentSomething == true, let at = report.account.lastSentAt {
            return .sent(notes: report.noteCount, papers: report.paperCount, at: at)
        }
        guard let at = report.account.lastCheckedAt ?? report.account.lastSentAt else { return .none }
        return .checked(notes: report.noteCount, papers: report.paperCount, at: at)
    }

    // MARK: Skipped

    /// Skipped's rows, each section sorted by title. A paper counts once it has a Margin that isn't gone.
    public var skipped: ZoteroSkipped {
        var result = ZoteroSkipped()
        let withMargins = Set(account.notes.values.filter { $0.marginGone != true }.map(\.itemId))
        for (itemId, paper) in account.papers where withMargins.contains(itemId) {
            switch paper.skip {
            case .notInMyLibrary?:
                result.notInMyLibrary.append(ZoteroSkippedRow(
                    itemId: itemId, title: paper.title, caption: Self.identifierCaption(paper), action: Self.openURL(paper).map { .open($0) }
                ))
            case .severalEntries?:
                let count = paper.entryCount ?? 2
                result.severalEntries.append(ZoteroSkippedRow(
                    itemId: itemId, title: paper.title, caption: "\(count) entries with \(Self.identifierCaption(paper))", action: nil
                ))
            case .noDOI?:
                result.noDOI.append(ZoteroSkippedRow(itemId: itemId, title: paper.title, caption: "PDF", action: .addDOI))
            case .refused?:
                result.refused.append(ZoteroSkippedRow(itemId: itemId, title: paper.title, caption: Self.identifierCaption(paper), action: nil))
            case nil:
                break
            }
        }
        func sorted(_ rows: [ZoteroSkippedRow]) -> [ZoteroSkippedRow] {
            rows.sorted {
                let order = $0.title.localizedStandardCompare($1.title)
                return order == .orderedSame ? $0.itemId < $1.itemId : order == .orderedAscending
            }
        }
        result.notInMyLibrary = sorted(result.notInMyLibrary)
        result.severalEntries = sorted(result.severalEntries)
        result.noDOI = sorted(result.noDOI)
        result.refused = sorted(result.refused)
        result.editedInZotero = account.notes.values.filter { $0.state == .changedInZotero && $0.marginGone != true }.count
        result.onDeletedMargins = account.notes.values.filter { $0.isInZotero && $0.marginGone == true }.count
        return result
    }

    /// "DOI 10.…" or "arXiv 2011.01808".
    static func identifierCaption(_ paper: ZoteroPaperRecord) -> String {
        if let doi = paper.effectiveDOI { return "DOI \(doi)" }
        if let arxiv = paper.arxivId { return "arXiv \(arxiv)" }
        return "PDF"
    }

    static func openURL(_ paper: ZoteroPaperRecord) -> URL? {
        if let doi = paper.effectiveDOI { return ZoteroPaperReader.doiAddress(doi) }
        if let arxiv = paper.arxivId { return URL(string: "https://arxiv.org/abs/" + arxiv) }
        return nil
    }

    /// Notes & Files' Zotero row: "12 notes", plus " · 3 papers skipped (2 not in My Library)" when papers were skipped;
    /// "Paused: …" when the page state pauses sending.
    public func destinationSummary(pageState: ZoteroPageState) -> (text: String, isFailure: Bool) {
        switch pageState {
        case .refused: return ("Paused: Zotero stopped taking the key", true)
        case .readOnly: return ("Paused: this key can\u{2019}t add notes", true)
        default: break
        }
        var text = ZoteroWords.notes(noteCount)
        let skipped = skipped
        if skipped.paperCount > 0 {
            text += " \u{00B7} " + (skipped.paperCount == 1 ? "1 paper skipped" : "\(skipped.paperCount) papers skipped")
            if let reason = skipped.largestReason { text += " (\(reason))" }
        }
        return (text, false)
    }

    // MARK: Preview

    /// The paper whose newest sent note has the latest `sentAt`, with that note. Nil when no note was sent.
    public var preview: ZoteroPreview? {
        let sent = account.notes.values.filter { $0.state == .sent && $0.sentAt != nil }
        guard let newest = sent.max(by: { ($0.sentAt!, $0.itemId) < ($1.sentAt!, $1.itemId) }),
              let paper = account.papers[newest.itemId] else { return nil }
        let count = liveNotes.filter { $0.itemId == newest.itemId }.count
        var meta: [String] = []
        if let authors = ZoteroWords.authorLine(paper.authors) { meta.append(authors) }
        if let year = paper.year { meta.append(String(year)) }
        meta.append(ZoteroWords.notes(count))
        return ZoteroPreview(
            itemId: newest.itemId, title: paper.title, metaLine: meta.joined(separator: " \u{00B7} "), noteCount: count,
            page: newest.page, words: newest.preview ?? ""
        )
    }

    /// The preview shows while sending is on, once a note was sent or when nothing is on any paper (then faint).
    public var showsPreview: Bool { preview != nil || nothingOnAnyPaper }
}

/// Counted words, shared by the screens.
public enum ZoteroWords {
    public static func notes(_ count: Int) -> String { count == 1 ? "1 note" : "\(count) notes" }
    public static func margins(_ count: Int) -> String { count == 1 ? "1 Margin" : "\(count) Margins" }
    public static func papers(_ count: Int) -> String { count == 1 ? "1 paper" : "\(count) papers" }

    /// "12 notes on 4 papers", "1 note on 1 paper".
    public static func notesOnPapers(notes: Int, papers: Int) -> String { "\(self.notes(notes)) on \(self.papers(papers))" }

    /// "Cryan & Dinan" for two, "Cryan et al." for three or more, the surname alone for one; nil for none.
    public static func authorLine(_ authors: [String]) -> String? {
        let surnames = authors.compactMap(surname)
        switch surnames.count {
        case 0: return nil
        case 1: return surnames[0]
        case 2: return "\(surnames[0]) & \(surnames[1])"
        default: return "\(surnames[0]) et al."
        }
    }

    /// "Cryan, John F." and "John F. Cryan" both give "Cryan".
    static func surname(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let comma = trimmed.firstIndex(of: ",") {
            let before = trimmed[..<comma].trimmingCharacters(in: .whitespaces)
            return before.isEmpty ? nil : before
        }
        return trimmed.split(separator: " ").last.map(String.init)
    }
}
