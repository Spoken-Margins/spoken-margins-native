import Foundation

/// What Settings tells a listener about which Margins leave the app as notes (#5034). The words live next to the
/// rules they describe, so a host test can hold them to `SessionExportMarkdownRenderer.writesMarginNote` (the
/// notes folder) and `ReadwiseHighlight(export:createdAt:)` (Readwise). Settings and the first-run "My notes"
/// step (#4672) read the same sentences.
public enum MarginNoteCoverage {
    /// The first sentences of the Notes Folder footer. Every spoken Margin gets a note, even before its transcript
    /// arrives (#171); a written Margin gets one when it has words.
    public static let notesFolderLead = "Writes each Margin, spoken or written, as a Markdown note in a folder you choose, such as an Obsidian vault. A spoken Margin’s note gets its words once it’s transcribed."

    /// The first words of the Readwise footer. A Margin is sent once it has words, so a spoken Margin goes when its
    /// transcript arrives and never as an empty note.
    public static let readwiseLead = "Each Margin, spoken or written, becomes a Readwise highlight once it has words"

    /// A spoken Margin always gets a note, even before or without a transcript (#171); a written one needs words.
    public static func writesNotesFolderNote(captureKind: InterjectionCaptureKind?, text: String?) -> Bool {
        SessionExportMarkdownRenderer.writesMarginNote(captureKind: captureKind, text: text)
    }

    /// The line under "Link notes for Obsidian" (#4727, #5553): what turning it on does.
    public static let linkNotesLine = "Readable names, linked to sources"

    /// The line under "Notes for people you mention" (#4727, #5553). The number is `VaultPeople.minimumMargins`.
    public static let personNotesLine = "When \(VaultPeople.minimumMargins) Margins mention them"

    /// The Obsidian group's footer (#5553): turning links on renames only notes this app wrote.
    public static let editedNotesFooter = "Notes you edited are never renamed or rewritten."

    /// Under the Notes picker while one note per source is chosen (#587, #5553).
    public static let perSourceShapeFooter = "Sources finished before you choose this don\u{2019}t get a note."

    /// Under "In each note" in the per-Margin shape (#5553).
    public static let eachNoteFooter = "Changing these rewrites notes this app wrote, never ones you edited."

    /// Readwise gets a Margin once it has words, spoken or written.
    public static func sendsReadwiseHighlight(text: String?) -> Bool {
        ReadwiseHighlight.hasWords(text)
    }
}
