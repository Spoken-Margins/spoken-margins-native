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

    /// Under "Link notes for Obsidian" while it is on (#4727).
    public static let linkedNotesFooter = "Each note links to its source, and each source to its publisher, so your Margins connect in Obsidian’s graph. Notes get readable names instead of codes. Notes this app wrote are renamed; notes you edited stay as they are."

    /// Under "Create notes for people" (#4727). The number is `VaultPeople.minimumMargins`.
    public static let personNotesFooter = "A person or organization you mention in at least \(VaultPeople.minimumMargins) Margins gets a note, so Margins about them connect. Names are found on this device. A Margin always links to a note already in this folder with that name or alias."

    /// Readwise gets a Margin once it has words, spoken or written.
    public static func sendsReadwiseHighlight(text: String?) -> Bool {
        ReadwiseHighlight.hasWords(text)
    }
}
