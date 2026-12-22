import Foundation

/// "Send the paper back" (#5603): someone giving feedback opens another person's PDF or Word file as "Their paper",
/// listens, talks back to it, and when they stop, the player offers a copy of the file with their Margins as comments.
///
/// The owner's plan of 2026-12-08: offer the commented copy "when they finish or stop, not after one Margin", call it
/// "Send the paper back", let them fix misheard words before it goes, never on a student's assignment sheet (#6007), and
/// keep the student's passages out of the teacher's notes folder and Readwise. The mark (`Item.feedbackPaper`) carries
/// both the offer and the notes skip, so a listener's own reading keeps today's behaviour.
public enum PaperBack {
    /// The pill's words and the sheet's title.
    public static let title = "Send the paper back"

    /// The first-run door and the item menu's toggle that mark a paper as someone else's.
    public static let markTitle = "Their paper"

    /// Whether the player offers "Send the paper back" for an item.
    /// - Parameters:
    ///   - isFeedbackPaper: the listener marked it as someone else's paper (`Item.feedbackPaper`).
    ///   - isDocument: it is a PDF or Word file (`isDocument(mediaType:sourceReference:sourceReferenceType:)`).
    ///   - isAssignment: it is the assignment sheet of a student's essay (#6007), where a commented copy means nothing.
    ///   - ownMarginTimes: when each of the listener's own active Margins on the item was made.
    ///   - sentBackAt: when the paper was last sent back (`Item.paperSentBackAt`); nil when never.
    /// - Returns: true only when there is something new to send: a Margin made after the last send (any, if never sent).
    public static func offers(
        isFeedbackPaper: Bool, isDocument: Bool, isAssignment: Bool, ownMarginTimes: [Date], sentBackAt: Date?
    ) -> Bool {
        guard isFeedbackPaper, isDocument, !isAssignment else { return false }
        guard let sentBackAt else { return !ownMarginTimes.isEmpty }
        return ownMarginTimes.contains { $0 > sentBackAt }
    }

    /// A PDF or a Word document, by the item's media type and file name: the two kinds the comment export writes
    /// (#4338, #4595). A "notes.pdf.docx" is Word, not a PDF.
    public static func isDocument(mediaType: String, sourceReference: String?, sourceReferenceType: String?) -> Bool {
        if isWord(sourceReference) { return true }
        return LibraryRowWording.isPDF(mediaType: mediaType, sourceReference: sourceReference, sourceReferenceType: sourceReferenceType)
    }

    public static func isWord(_ sourceReference: String?) -> Bool {
        guard let name = sourceReference?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else { return false }
        return name.hasSuffix(".docx")
    }

    /// The words a "Fix the words" save stores: trimmed, with runs of blank lines kept as one paragraph break. Nil when
    /// nothing would change or nothing is left, so Save writes nothing.
    public static func fixedWords(_ edited: String, replacing current: String) -> String? {
        let trimmed = edited.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let paragraphs = trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .split(separator: "", omittingEmptySubsequences: true)
            .map { $0.joined(separator: "\n") }
        let words = paragraphs.joined(separator: "\n\n")
        return words == current.trimmingCharacters(in: .whitespacesAndNewlines) ? nil : words
    }
}
