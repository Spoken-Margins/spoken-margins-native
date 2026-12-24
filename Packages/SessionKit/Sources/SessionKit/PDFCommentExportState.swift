import Foundation

/// What the "PDF with your Margins" sheet shows and offers, as a value (#4338, PR 5). The same sheet serves a Word
/// document (#4595): `document` says which, and a Word comment has no page, so its rows carry no page label and stay in
/// the order of the text.
///
/// The sheet lists the listener's own Margins in page order, each with where its comment will land, lets them leave
/// some out, and says what the button will do. None of that needs PDFKit, so it is decided here and host-tested; the
/// app gives it the plan (`MarginCommentPlan`) and, once PDFKit has placed the comments, where each one went.
public struct PDFCommentExportState: Equatable, Sendable {
    /// What the copy is made from: the listener's kept PDF or their kept Word document.
    public enum Document: Equatable, Sendable {
        case pdf
        case word

        public var sheetTitle: String {
            switch self {
            case .pdf: return "PDF with your Margins"
            case .word: return "Word document with your Margins"
            }
        }

        /// The item ⋯ menu entry that opens the sheet.
        public var menuTitle: String {
            switch self {
            case .pdf: return "Export PDF with Margins"
            case .word: return "Export Word document with Margins"
            }
        }

        public var fileExtension: String {
            switch self {
            case .pdf: return "pdf"
            case .word: return "docx"
            }
        }

        /// The name the file takes when the item's title leaves nothing usable.
        var fallbackName: String {
            switch self {
            case .pdf: return "PDF"
            case .word: return "Word document"
            }
        }

        var noun: String {
            switch self {
            case .pdf: return "PDF"
            case .word: return "Word document"
            }
        }
    }

    /// Where one comment landed, reduced to what the sheet says. `PDFMarginPlacement` (SessionKitPDF) is the full answer.
    public enum Spot: Equatable, Sendable {
        /// On the sentence (or the start of it) on this zero-based page.
        case sentence(page: Int)
        /// No exact place: a note at the top of this zero-based page.
        case pageNote(page: Int)
        /// Word: on the whole sentence, or on its start when only that was found (`whole` false).
        case wordSentence(whole: Bool)
        /// Word: the sentence was not found, so the comment covers the paragraph that held it.
        case wordParagraph
        /// Word: neither was found, so the comment covers the first paragraph with text.
        case wordFirstParagraph
    }

    public enum RowStatus: Equatable, Sendable {
        case onItsSentence
        /// Word: the whole sentence was not found, so the comment starts the sentence.
        case onItsSentenceStart
        /// Word: the sentence was not found; the comment covers its paragraph.
        case inItsParagraph
        /// Word: nothing was found; the comment covers the first paragraph.
        case atTheStart
        /// `page` is the zero-based page; the words say it one-based.
        case pageNoExactSpot(page: Int)
        case transcriptPending
        case noTranscript
        /// This iPhone has no copy of the PDF yet, so where the comment lands is not known until the listener chooses the
        /// file (#4338, PR 6). It will be sent once they do.
        case waitingForPDF

        /// Whether the listener can choose to send this Margin at all. A Margin with no words is left out.
        public var canBeIncluded: Bool {
            switch self {
            case .onItsSentence, .onItsSentenceStart, .inItsParagraph, .atTheStart, .pageNoExactSpot, .waitingForPDF: return true
            case .transcriptPending, .noTranscript: return false
            }
        }

        /// The row's second line. Always words and an icon, never colour alone.
        public var words: String {
            switch self {
            case .onItsSentence: return "On its sentence"
            case .onItsSentenceStart: return "On the start of its sentence"
            case .inItsParagraph: return "On its paragraph, no exact sentence"
            case .atTheStart: return "On the first paragraph, no exact spot"
            case .pageNoExactSpot(let page): return "On page \(page + 1), no exact spot"
            case .transcriptPending: return "Left out: transcript not ready yet"
            case .noTranscript: return "Left out: no transcript"
            case .waitingForPDF: return "Waiting for the PDF"
            }
        }

        /// An SF Symbol name for the status.
        public var systemImage: String {
            switch self {
            case .onItsSentence: return "text.quote"
            case .onItsSentenceStart: return "text.quote"
            case .inItsParagraph: return "text.alignleft"
            case .atTheStart: return "arrow.up.doc"
            case .pageNoExactSpot: return "doc"
            case .transcriptPending: return "hourglass"
            case .noTranscript: return "exclamationmark.bubble"
            case .waitingForPDF: return "questionmark.folder"
            }
        }
    }

    public struct Row: Equatable, Sendable, Identifiable {
        public var id: String
        /// "p. 4", or nil when no page is known.
        public var pageLabel: String?
        /// The words the comment will carry. A Margin with none shows "Spoken Margin".
        public var text: String
        public var status: RowStatus
        public var isIncluded: Bool
        /// The author has a tidy version of this spoken Margin to answer (#4339). The row says so and opens the Tidy
        /// version card; until they approve it, the comment carries their own words.
        public var tidyToReview: Bool = false
    }

    /// The row line for a Margin with a tidy version waiting (#4338's Design), and its SF Symbol.
    public static let tidyToReviewWords = "Tidy version to review"
    public static let tidyToReviewSystemImage = "wand.and.stars"

    public enum Phase: Equatable, Sendable {
        /// Finding where each Margin goes (placement runs off the main thread).
        case loading
        case ready
        /// The copy is being made. Rows are locked and a second tap does nothing.
        case exporting
        /// The copy could not be made; the Margins and the PDF are unchanged.
        case writeFailed
        /// The file takes no comments (a password, or its owner turned comments off).
        case locked
        /// The kept file or the item's text could not be read, so no comment can be placed.
        case unreadable
        /// This iPhone has no copy of the PDF (added before copies were kept, or synced from another iPhone): the sheet asks
        /// the listener to choose the same file (#4338, PR 6).
        case originalMissing
        /// The file the listener chose is not the PDF the item was made from, or takes no comments. They can choose another.
        case wrongFile(PDFOriginalCheck.Refusal)
    }

    public private(set) var rows: [Row]
    public private(set) var phase: Phase
    /// The name each comment carries, as typed. Use `authorForComments` for what is written.
    public var authorName: String
    public let document: Document

    /// The longest name a comment carries.
    public static let authorNameLimit = 80

    /// - Parameters:
    ///   - plan: the listener's own Margins, in text order.
    ///   - spots: where each Margin of the plan was placed, by Margin id, or nil while placement is still running.
    ///   - authorName: the name last used on comments, or empty.
    public init(plan: MarginCommentPlan, spots: [String: Spot]?, authorName: String = "", document: Document = .pdf) {
        self.init(plan: plan, spots: spots, authorName: authorName, document: document, waitingForPDF: false)
    }

    /// The sheet for a PDF this iPhone has no copy of (#4338, PR 6): the listener's Margins by the page the item's text
    /// puts them on, each "Waiting for the PDF", and a card asking for the file. Nothing can be exported until a file is
    /// chosen and accepted (`PDFOriginalCheck`); the sheet is then built again with the spots found in it.
    public static func waitingForOriginal(plan: MarginCommentPlan, authorName: String = "") -> PDFCommentExportState {
        PDFCommentExportState(plan: plan, spots: nil, authorName: authorName, document: .pdf, waitingForPDF: true)
    }

    private init(plan: MarginCommentPlan, spots: [String: Spot]?, authorName: String, document: Document, waitingForPDF: Bool) {
        self.authorName = authorName
        self.document = document
        self.phase = waitingForPDF ? .originalMissing : (spots == nil ? .loading : .ready)
        let built: [(page: Int?, row: Row)] = plan.entries.map { entry in
            let status: RowStatus
            let page: Int?
            switch entry.status {
            case .transcriptPending:
                status = .transcriptPending
                page = entry.pageIndex
            case .noTranscript:
                status = .noTranscript
                page = entry.pageIndex
            case .included where waitingForPDF:
                status = .waitingForPDF
                page = entry.pageIndex
            case .included:
                switch spots?[entry.marginId] {
                case .sentence(let found)?:
                    status = .onItsSentence
                    page = found
                case .pageNote(let found)?:
                    status = .pageNoExactSpot(page: found)
                    page = found
                case .wordSentence(let whole)?:
                    status = whole ? .onItsSentence : .onItsSentenceStart
                    page = nil
                case .wordParagraph?:
                    status = .inItsParagraph
                    page = nil
                case .wordFirstParagraph?:
                    status = .atTheStart
                    page = nil
                case nil:
                    // Still placing (or this Margin could not be placed at all): the page the plan hinted at. A Word
                    // document has no pages, so a comment not placed yet is said to be on the first paragraph.
                    if document == .word {
                        status = .atTheStart
                        page = nil
                    } else {
                        let hint = entry.pageIndex ?? 0
                        status = .pageNoExactSpot(page: hint)
                        page = entry.pageIndex
                    }
                }
            }
            let words = entry.commentText.trimmingCharacters(in: .whitespacesAndNewlines)
            let row = Row(
                id: entry.marginId,
                pageLabel: page.map { "p. \($0 + 1)" },
                text: words.isEmpty ? "Spoken Margin" : words,
                status: status,
                isIncluded: status.canBeIncluded,
                tidyToReview: entry.status == .included && entry.tidyToReview
            )
            return (page, row)
        }
        // By the page each comment lands on, then the plan's order (the text order), so a comment found on the page before
        // its hint still reads in page order. A row with no page known goes last.
        self.rows = built.enumerated()
            .sorted { lhs, rhs in
                let (left, right) = (lhs.element.page ?? Int.max, rhs.element.page ?? Int.max)
                return left != right ? left < right : lhs.offset < rhs.offset
            }
            .map(\.element.row)
    }

    // MARK: - What the sheet reads

    public var includedIds: [String] { rows.filter(\.isIncluded).map(\.id) }
    public var includedCount: Int { rows.filter(\.isIncluded).count }
    public var canExport: Bool { phase == .ready && includedCount > 0 }
    /// Rows can be toggled and the name edited only while the sheet is waiting for the listener.
    public var isEditable: Bool { phase == .ready }

    /// Whether a row's "Tidy version to review" can be opened: not while the comments are being placed or the copy made,
    /// since the words would change under them.
    public var canReviewTidy: Bool {
        switch phase {
        case .loading, .exporting: return false
        default: return true
        }
    }

    /// Whether the sheet is asking for the PDF: no copy on this iPhone, or the chosen file was refused.
    public var asksForFile: Bool {
        switch phase {
        case .originalMissing, .wrongFile: return true
        default: return false
        }
    }

    /// The card above the list while the sheet asks for the PDF, nil otherwise.
    public var fileCardMessage: String? {
        switch phase {
        case .originalMissing: return Self.originalMissingMessage
        case .wrongFile(let refusal): return refusal.message
        default: return nil
        }
    }

    /// The card's button: "Choose the PDF" the first time, "Choose another" after a refusal.
    public var chooseFileTitle: String? {
        switch phase {
        case .originalMissing: return "Choose the PDF"
        case .wrongFile: return "Choose another"
        default: return nil
        }
    }

    public static let originalMissingMessage =
        "This iPhone doesn't have a copy of this PDF. Choose the same file and your comments go into it."

    /// The pinned button's words.
    public var buttonTitle: String {
        if phase == .exporting { return "Placing comments…" }
        switch includedCount {
        case 0: return "Nothing to export"
        case 1: return "Export 1 comment"
        default: return "Export \(includedCount) comments"
        }
    }

    /// The name written on each comment: trimmed, one line, at most `authorNameLimit` characters. Empty means no author.
    public var authorForComments: String { Self.normalizedAuthor(authorName) }

    public static func normalizedAuthor(_ name: String) -> String {
        let oneLine = name.split(whereSeparator: \.isNewline).joined(separator: " ")
        let trimmed = oneLine.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(authorNameLimit)).trimmingCharacters(in: .whitespaces)
    }

    public static func leadLine(title: String, document: Document = .pdf) -> String {
        document == .word
            ? "Makes a copy of “\(title)” with each of your Margins as a Word comment on its sentence. The original stays as it is."
            : "Makes a copy of “\(title)” with each of your Margins as a comment on its sentence. The original stays as it is."
    }

    public static let footnote = "Only your own Margins are included. Spoken Margins go as their words; the recording stays on your iPhone."

    /// The banner after the share sheet reports the file was sent.
    public static func doneMessage(count: Int) -> String {
        count == 1 ? "Exported 1 comment." : "Exported \(count) comments."
    }

    public static let writeFailedMessage = writeFailedMessage(document: .pdf)
    public static let lockedMessage = "This PDF is locked, so comments can't be added to it."
    public static let unreadableMessage = unreadableMessage(document: .pdf)

    public static func writeFailedMessage(document: Document) -> String {
        "Couldn't make the copy. Your Margins and the \(document.noun) are unchanged."
    }

    public static func unreadableMessage(document: Document) -> String {
        "Couldn't read this \(document.noun). Your Margins and the \(document.noun) are unchanged."
    }

    // MARK: - What the listener does

    /// Includes or leaves out one Margin. A Margin with no words cannot be included, and nothing changes while the
    /// sheet is loading, exporting or showing a refusal.
    public mutating func toggle(_ id: String) {
        guard isEditable, let index = rows.firstIndex(where: { $0.id == id }), rows[index].status.canBeIncluded else { return }
        rows[index].isIncluded.toggle()
    }

    /// Takes each row's words and "Tidy version to review" from `plan` again, after the author answered a tidy version
    /// (#4339). What is included, the order, where each comment lands and the sheet's phase stay as they were.
    public mutating func updateWords(from plan: MarginCommentPlan) {
        let byId = Dictionary(plan.entries.map { ($0.marginId, $0) }, uniquingKeysWith: { first, _ in first })
        for index in rows.indices {
            guard let entry = byId[rows[index].id], entry.status == .included else { continue }
            let words = entry.commentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { rows[index].text = words }
            rows[index].tidyToReview = entry.tidyToReview
        }
    }

    /// Starts an export. False (and no change) when one is running already or there is nothing to send, so a second tap
    /// starts nothing.
    public mutating func beginExport() -> Bool {
        guard canExport else { return false }
        phase = .exporting
        return true
    }

    /// Goes back to waiting for the listener: the share sheet was cancelled, or the copy failed (`failed`).
    public mutating func endExport(failed: Bool) {
        guard phase == .exporting else { return }
        phase = failed ? .writeFailed : .ready
    }

    /// "Try again" after a failure: back to the full list.
    public mutating func dismissFailure() {
        if phase == .writeFailed { phase = .ready }
    }

    /// The listener chose a file: the sheet shows "Finding where each Margin goes…" while it is checked. False (and no
    /// change) unless the sheet was asking for the file, so a second pick while one is checked starts nothing.
    public mutating func beginCheckingChosenFile() -> Bool {
        guard asksForFile else { return false }
        phase = .loading
        return true
    }

    /// The chosen file was refused: the card says why and offers "Choose another".
    public mutating func refuseChosenFile(_ refusal: PDFOriginalCheck.Refusal) {
        guard phase == .loading else { return }
        phase = .wrongFile(refusal)
    }

    /// The file takes no comments.
    public mutating func markLocked() {
        phase = .locked
    }

    /// The file or the item's text could not be read.
    public mutating func markUnreadable() {
        phase = .unreadable
    }
}

/// The name of the exported copy: `<title> (with Margins).pdf` (#4338, PR 5).
public enum PDFCommentExportFileName {
    public static let suffix = " (with Margins)"
    public static let titleLimit = 120

    /// `title` with slashes, colons and control characters made spaces, runs of white space made one, trimmed and capped
    /// at `titleLimit` characters. An empty result reads "PDF".
    public static func make(title: String) -> String { make(title: title, document: .pdf) }

    /// The same for a Word document: `<title> (with Margins).docx`, and "Word document" when the title leaves nothing.
    ///
    /// `sourceReference` is the item's `externalReference`: the picked file's name, or the address it came from. When
    /// the usual name is that file's own (an exported copy added again keeps the document's title), the copy is
    /// `<title> (with Margins 2)`, then 3 and so on, so saving it beside the source doesn't offer to replace it (#6890).
    public static func make(
        title: String, document: PDFCommentExportState.Document, sourceReference: String? = nil
    ) -> String {
        var cleaned = ""
        for scalar in title.unicodeScalars {
            let bad = scalar == "/" || scalar == "\\" || scalar == ":" || scalar.properties.generalCategory == .control
                || scalar.properties.generalCategory == .format || scalar.properties.isWhitespace
            cleaned.unicodeScalars.append(bad ? " " : scalar)
        }
        let collapsed = cleaned.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        var name = String(collapsed.prefix(titleLimit)).trimmingCharacters(in: .whitespaces)
        // A leading dot would hide the file.
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { name = document.fallbackName }
        let usual = name + suffix + "." + document.fileExtension
        guard let sourceReference, let number = copyNumber(of: sourceReference, name: name, document: document) else {
            return usual
        }
        return copyName(name, number: number + 1, document: document)
    }

    private static func copyName(_ name: String, number: Int, document: PDFCommentExportState.Document) -> String {
        let mark = number == 1 ? suffix : String(suffix.dropLast()) + " \(number))"
        return name + mark + "." + document.fileExtension
    }

    /// Which numbered copy of `name` the source file is, or nil when it is none of them. Letter case doesn't tell two
    /// files apart here. A PDF from the share sheet was recorded with every run of other characters as one "-"
    /// (`SourceLinkHandoffStore.makePDFDestination`), parentheses included, so both sides are compared that way.
    private static func copyNumber(
        of sourceReference: String, name: String, document: PDFCommentExportState.Document
    ) -> Int? {
        let fromShareSheet = sourceReference.hasPrefix(ToolbarPDFHandoff.sharedFilePrefix)
        let address = sourceReference.contains("://") ? URL(string: sourceReference) : nil
        let fileName = address?.lastPathComponent ?? (sourceReference as NSString).lastPathComponent
        func key(_ value: String) -> String {
            guard fromShareSheet else { return value.lowercased() }
            return value.replacingOccurrences(of: #"[^A-Za-z0-9._ -]+"#, with: "-", options: .regularExpression)
                .lowercased()
        }
        let source = key(fileName)
        return (1...99).first { key(copyName(name, number: $0, document: document)) == source }
    }
}
