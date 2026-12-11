import Foundation

/// The words of the older-folder cards on a notes folder's page (#5551), host-tested.
public enum OlderFolderCardWords {
    /// What an older folder writes today, as the switch card needs it.
    public struct OldFolder: Equatable, Sendable {
        public var linksNotes: Bool
        public var starredOnly: Bool
        public var createsPersonNotes: Bool
        public init(linksNotes: Bool, starredOnly: Bool, createsPersonNotes: Bool) {
            self.linksNotes = linksNotes; self.starredOnly = starredOnly; self.createsPersonNotes = createsPersonNotes
        }
    }

    /// A linked folder's names are readable already, so its card asks the other question.
    public static func switchTitle(_ folder: OldFolder) -> String {
        folder.linksNotes ? "How should Margins arrive?" : "Give new notes readable names"
    }

    /// Whether the card shows the "Now" name: only plain folders, whose names are the code names.
    public static func showsNowName(_ folder: OldFolder) -> Bool { !folder.linksNotes }

    public static let eyebrow = "Choose how they arrive"

    /// The one line under the card, only when switching drops something; nil otherwise.
    public static func dropsLine(_ folder: OldFolder) -> String? {
        let dropsPeople = folder.linksNotes || folder.createsPersonNotes
        switch (folder.starredOnly, dropsPeople) {
        case (true, true): return "New notes hold every Margin, not only starred ones, and make no notes for people or publishers."
        case (true, false): return "New notes hold every Margin, not only starred ones."
        case (false, true): return "New notes make no notes for people or publishers."
        case (false, false): return nil
        }
    }

    public static let pictureHint = "Switches this folder to readable names."

    // MARK: Older notes card

    public static func olderNotesTitle(_ count: Int) -> String {
        count == 1 ? "1 older note still has a code name" : "\(count) older notes still have code names"
    }

    public static func renameButton(_ count: Int) -> String {
        count == 1 ? "Rename 1 Note" : "Rename \(count) Notes"
    }

    public static func renaming(_ count: Int) -> String {
        count == 1 ? "Renaming 1 note…" : "Renaming \(count) notes…"
    }

    public static func renameHint(example new: String) -> String {
        "Gives them names like \(withoutExtension(new))."
    }

    public static func confirmTitle(_ count: Int) -> String {
        count == 1 ? "Rename 1 note?" : "Rename \(count) notes?"
    }

    public static func confirmMessage(example: OlderNotesCount.Example) -> String {
        "\(OlderNoteName.short(fileName: example.old)) becomes “\(example.new)”. Notes you changed keep their names. "
            + "A link you made to an old name will stop working."
    }

    public static func renamedTitle(_ count: Int) -> String {
        count == 1 ? "1 note renamed" : "\(count) notes renamed"
    }

    /// Nil when no note was kept.
    public static func keptLine(_ kept: Int) -> String? {
        switch kept {
        case 0: return nil
        case 1: return "1 you changed kept its name."
        default: return "\(kept) you changed kept their names."
        }
    }

    public static func failedLine(_ failed: [OlderNotesRenameResult.Failure]) -> String? {
        guard let first = failed.first else { return nil }
        return "Couldn't rename \(failed.count): \(first.message)"
    }

    // MARK: Missing notes folder

    /// The notes folder's own name: the last part of `notesSubfolder`, or the picked folder's name with none.
    public static func notesFolderName(notesSubfolder: String?, pickedName: String) -> String {
        guard let sub = notesSubfolder, let last = sub.split(separator: "/").last, !last.isEmpty else { return pickedName }
        return String(last)
    }

    public static func missingTitle(_ notesFolderName: String) -> String { "Can't find \(notesFolderName)" }
    public static let missingLine = "Renamed or moved it? Choose it where it is now."
    public static let chooseAgain = "Choose It Again"
    public static let makeNew = "Make a New Folder"

    static func withoutExtension(_ name: String) -> String {
        name.hasSuffix(".md") ? String(name.dropLast(3)) : name
    }
}
