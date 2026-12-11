import Foundation

/// Owns only app-generated files. The journal is committed before the write, so
/// retries after interruption reconcile either the old or intended new bytes.
/// A note the listener edited is left as is and counted, not reported as a failure (#581).
///
/// A file is the app's own only when it reads back, as text, with exactly the bytes the app wrote. A file that can't be
/// read (another encoding, cut off by a sync conflict, not downloaded from iCloud) is never the app's: it is not written
/// over, renamed away or deleted. Every removal goes through `deleteIfUnchanged`, which takes the digest the caller read
/// and re-reads the file under coordination, so no path can delete a file it hasn't just seen holding the app's bytes.
public actor AutomaticMarginWriter {
    /// `fileName` is the name the note was first written under, kept only for notes that ask for a name (#587), so a
    /// journal written by an earlier build decodes as it was and a Margin note's entry stays as it was.
    /// `nameStyle` is how a linked note (#4727) was named: `linked` (readable, from its words or title) or
    /// `linked-place` (a spoken Margin named by its place until its words arrive). Nil for every other note. An earlier
    /// build decodes the entry and ignores it.
    struct Entry: Codable {
        var previous: String?
        var intended: String
        var fileName: String?
        var nameStyle: String?
        /// The app's old copy of a renamed note, and the digest it must still have to be removed (#4727). Kept until
        /// the old file is gone, so a pass stopped between writing the new file and removing the old one finishes later.
        var pendingDelete: String?
        var pendingDeleteDigest: String?
        init(previous: String?, intended: String, fileName: String? = nil, nameStyle: String? = nil) {
            self.previous = previous; self.intended = intended; self.fileName = fileName; self.nameStyle = nameStyle
        }
    }
    /// `fileName` is the name an item note asks for; nil gives `Margin-<digest of id>.md`.
    public struct Note: Sendable {
        /// What a linked note (#4727) does when its name is taken by a file the app didn't write.
        public enum Clash: Sendable {
            /// Take the next free name: `Name 2.md`, `Name 3.md`. A Margin note: nothing links to it by name.
            case suffix
            /// Write nothing: a source, publisher or person note whose name is already the listener's note. Its links
            /// point at that note, so another name would leave them pointing at the wrong file.
            case skip
        }
        public let id: String
        public let markdown: String
        public var fileName: String?
        /// Nil for every note but a linked one (#4727).
        public var nameStyle: String?
        public var clash: Clash
        public init(id: String, markdown: String, fileName: String? = nil, nameStyle: String? = nil, clash: Clash = .suffix) {
            self.id = id; self.markdown = markdown; self.fileName = fileName; self.nameStyle = nameStyle; self.clash = clash
        }
    }

    /// What linked notes need from the journal and the folder before a pass is composed (#4727).
    public struct LinkState: Sendable {
        /// The name (with `.md`) a linked note already has, by the digest of its note id.
        public var pinned: [String: String] = [:]
        /// Every name the writer has used in this folder, linked or not.
        public var reserved: Set<String> = []
        /// The name each note has now, any style, by the digest of its note id: a note may take its own name again.
        public var own: [String: String] = [:]
        /// The listener's own notes in the folder; nil when the caller didn't ask for a scan.
        public var index: VaultNoteIndex?

        public func pinnedName(noteID: String) -> String? { pinned[ListeningEdition.digest(noteID)] }
        public func ownName(noteID: String) -> String? { own[ListeningEdition.digest(noteID)] }
    }

    public static let linkedStyle = "linked"
    public static let linkedPlaceStyle = "linked-place"
    let journalURL: URL
    public init(journalURL: URL) { self.journalURL = journalURL }

    /// The journal's names for this destination, and with `scanFolder` the listener's own notes in the folder (the
    /// app's files left out). Reading a big folder takes a while, so the caller scans on full passes only.
    public func linkState(folder: URL, destinationID: String, scanFolder: Bool) throws -> LinkState {
        let journal = try loadJournal()
        var state = LinkState()
        let prefix = destinationID + ":"
        for (key, entry) in journal where key.hasPrefix(prefix) {
            let name = entry.fileName ?? "Margin-\(key.dropFirst(prefix.count)).md"
            state.reserved.insert(name)
            state.own[String(key.dropFirst(prefix.count))] = name
            if entry.nameStyle?.hasPrefix(Self.linkedStyle) == true, let fileName = entry.fileName {
                state.pinned[String(key.dropFirst(prefix.count))] = fileName
            }
        }
        if scanFolder {
            let granted = Self.beginAccess(to: folder)
            defer { if granted { Self.endAccess(to: folder) } }
            state.index = VaultNoteIndex.scan(folder: folder, excluding: state.reserved)
        }
        return state
    }

    /// One plain entry of the journal, as the older-notes rename (#5551) reads it.
    public struct JournalEntry: Equatable, Sendable {
        /// The digest of the note's id: the key after `<destination id>:`.
        public var noteDigest: String
        public var intended: String
        public var previous: String?
        public var fileName: String?
        public var nameStyle: String?
        /// The name the note has in its folder now.
        public var currentName: String { fileName ?? "Margin-\(noteDigest).md" }
    }

    /// This destination's entries, read-only: the older-notes rename (#5551) counts and renames from them.
    public func entries(forDestination destinationID: String) throws -> [JournalEntry] {
        let prefix = destinationID + ":"
        return try loadJournal().compactMap { key, entry in
            guard key.hasPrefix(prefix) else { return nil }
            return JournalEntry(
                noteDigest: String(key.dropFirst(prefix.count)), intended: entry.intended, previous: entry.previous,
                fileName: entry.fileName, nameStyle: entry.nameStyle
            )
        }.sorted { $0.noteDigest < $1.noteDigest }
    }

    /// Records new names for notes the older-notes rename (#5551) moved, by the digest of each note's id. An entry that
    /// isn't there any more is left out; nothing else in an entry changes.
    public func setFileNames(_ names: [String: String], destinationID: String) throws {
        guard !names.isEmpty else { return }
        var journal = try loadJournal()
        for (noteDigest, name) in names {
            let key = destinationID + ":" + noteDigest
            guard journal[key] != nil else { continue }
            journal[key]?.fileName = name
        }
        try saveJournal(journal)
    }

    private func saveJournal(_ journal: [String: Entry]) throws {
        try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(journal).write(to: journalURL, options: .atomic)
    }

    private func loadJournal() throws -> [String: Entry] {
        guard FileManager.default.fileExists(atPath: journalURL.path) else { return [:] }
        return try JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: journalURL))
    }

    public func deliver(_ notes: [Note], to folder: URL, destinationID: String) throws -> MarginNoteDelivery.Summary {
        try deliverReportingKeptEdits(notes, to: folder, destinationID: destinationID).summary
    }

    /// `deliver`, plus which notes the listener had edited and were left as they are, so a pass that
    /// covers only some notes can still report the whole folder (#1192).
    /// `skippedIDs` are linked hub notes (#4727) written nowhere because their name is the listener's own note.
    public func deliverReportingKeptEdits(
        _ notes: [Note], to folder: URL, destinationID: String
    ) throws -> (summary: MarginNoteDelivery.Summary, keptEditIDs: Set<String>, skippedIDs: Set<String>) {
        var keptEditIDs: Set<String> = []
        var skippedIDs: Set<String> = []
        var journal = try loadJournal()
        var summary = MarginNoteDelivery.Summary()
        let granted = Self.beginAccess(to: folder)
        defer { if granted { Self.endAccess(to: folder) } }
        for note in notes {
            let id = ListeningEdition.digest(note.id)
            let key = destinationID + ":" + id
            if let pending = journal[key]?.pendingDelete {
                // Removed only while it still holds what the app wrote; an edit since then keeps it.
                if let expected = journal[key]?.pendingDeleteDigest {
                    Self.deleteIfUnchanged(folder.appendingPathComponent(pending), digest: expected)
                }
                journal[key]?.pendingDelete = nil
                journal[key]?.pendingDeleteDigest = nil
                try saveJournal(journal)
            }
            let old = journal[key]
            let digest = ListeningEdition.digest(note.markdown)
            // The same note as builds before #6003 wrote it, under "Spoken Margins AI Handoff: <title>". A file holding
            // exactly that is the app's own and current: it is neither rewritten nor taken for the listener's edit.
            let legacyDigest = ListeningEdition.digest(SessionExportMarkdownRenderer.withLegacyHeadings(note.markdown))
            // An item's title can change after its note was written; the first name stays, so the note is rewritten
            // in place and no second copy appears (#587). A linked note (#4727) keeps its name the same way, and moves
            // only when its naming style changes (a plain note becoming linked, or a spoken Margin's words arriving).
            var requestedName = old?.fileName ?? note.fileName
            var nameStyle = old?.nameStyle
            var movingFrom: URL?
            // The digest the old file was read with when it was judged the app's own: the only bytes it may be deleted with.
            var movingDigest: String?
            if let style = note.nameStyle, old?.nameStyle != style {
                let oldName = old.map { $0.fileName ?? "Margin-\(id).md" }
                let oldFile = oldName.map { folder.appendingPathComponent($0) }
                var reservedNames = Set(journal.filter { $0.key.hasPrefix(destinationID + ":") && $0.key != key }
                    .map { $0.value.fileName ?? "Margin-\($0.key.dropFirst(destinationID.count + 1)).md" })
                var keeping = oldName
                // The old copy iCloud hasn't downloaded can't be compared or removed: renaming now would leave it beside
                // the new note once it downloads. The rename waits for the download, which is asked for now.
                if let oldFile, !FileManager.default.fileExists(atPath: oldFile.path), SpokenNoteFolderWriter.isTaken(oldFile) {
                    Self.requestDownload(of: oldFile)
                    summary.failures.append("\(oldFile.lastPathComponent) is waiting for iCloud to download it; it will be updated on a later pass.")
                    continue
                }
                if let old, let oldFile, FileManager.default.fileExists(atPath: oldFile.path) {
                    let current = Self.textDigest(at: oldFile)
                    // The app's own bytes: the last write, the one before it (a write stopped after its journal entry), or
                    // exactly this note. A file that can't be read is never the app's: `old.previous` is nil after a first
                    // write into an empty name, so `nil == nil` would otherwise take an unreadable edit for the app's copy.
                    if let current, current == old.intended || current == old.previous || current == digest || current == legacyDigest {
                        movingFrom = oldFile
                        movingDigest = current
                    } else if note.clash == .skip, let oldName {
                        // The listener edited a source note: it stays as it is, now theirs, and the linked note is written
                        // under its own name, because Margin notes link to that name.
                        reservedNames.insert(oldName)
                        keeping = nil
                    } else {
                        // The listener edited a Margin note: it stays where it is, as it is. Nothing links to it by name.
                        summary.keptEdits += 1
                        keptEditIDs.insert(note.id)
                        continue
                    }
                }
                guard let free = Self.freeName(
                    wanted: note.fileName ?? "Margin-\(id).md", markdownDigest: digest, noteID: note.id, clash: note.clash,
                    in: folder, reserved: reservedNames, keeping: keeping
                ) else { skippedIDs.insert(note.id); continue }
                if free.name == oldName { movingFrom = nil; movingDigest = nil }
                requestedName = free.name
                nameStyle = style
            }
            let file = folder.appendingPathComponent(requestedName ?? "Margin-\(id).md")
            // A note iCloud hasn't downloaded can't be compared with what the app wrote, so it may hold the listener's edit:
            // nothing is written over it until it is downloaded, which is asked for now.
            if !FileManager.default.fileExists(atPath: file.path), SpokenNoteFolderWriter.isTaken(file) {
                Self.requestDownload(of: file)
                summary.failures.append("\(file.lastPathComponent) is waiting for iCloud to download it; it will be updated on a later pass.")
                continue
            }
            var writeError: Error?
            var keptEdit = false
            let coordinationError = Self.coordinateWriting(at: file) { coordinated in
                do {
                    let existing = FileManager.default.fileExists(atPath: coordinated.path)
                        ? try String(contentsOf: coordinated, encoding: .utf8) : nil
                    let actual = existing.map(ListeningEdition.digest)
                    let action = actual == legacyDigest
                        ? MarginNoteDelivery.Action.upToDate
                        : MarginNoteDelivery.action(
                            existing: actual, intended: digest, journalPrevious: old?.previous, journalIntended: old?.intended
                        )
                    switch action {
                    case .upToDate:
                        if old == nil || old?.nameStyle != nameStyle || old?.fileName != requestedName {
                            journal[key] = Entry(previous: actual, intended: digest, fileName: requestedName, nameStyle: nameStyle)
                            try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try JSONEncoder().encode(journal).write(to: journalURL, options: .atomic)
                        }
                        return
                    case .keepListenerEdit:
                        keptEdit = true
                        return
                    case .write:
                        break
                    }
                    var entry = Entry(previous: actual, intended: digest, fileName: requestedName, nameStyle: nameStyle)
                    if let movingFrom, let movingDigest {
                        entry.pendingDelete = movingFrom.lastPathComponent
                        entry.pendingDeleteDigest = movingDigest
                    }
                    journal[key] = entry
                    try saveJournal(journal)
                    try Data(note.markdown.utf8).write(to: coordinated, options: .atomic)
                } catch { writeError = error }
            }
            // The new file and the journal are written; only now does the app's unedited old copy go (#4727). A crash
            // before this leaves both, and the next pass finds the old copy unedited and removes it then.
            // Only the exact bytes judged the app's own above are removed; a file gone, unreadable or edited since stays.
            if coordinationError == nil, writeError == nil, !keptEdit, let movingFrom, let movingDigest {
                Self.deleteIfUnchanged(movingFrom, digest: movingDigest)
                if Self.textDigest(at: movingFrom) != movingDigest, journal[key]?.pendingDelete != nil {
                    journal[key]?.pendingDelete = nil
                    journal[key]?.pendingDeleteDigest = nil
                    try? saveJournal(journal)
                }
            }
            if let error = coordinationError ?? writeError as NSError? {
                summary.failures.append(error.localizedDescription)
            } else if keptEdit {
                summary.keptEdits += 1
                keptEditIDs.insert(note.id)
            } else { summary.saved += 1 }
        }
        if let message = MarginNoteDelivery.failureMessage(summary) {
            throw EditionError.invalid(message)
        }
        return (summary, keptEditIDs, skippedIDs)
    }

    /// The first name a linked note can take (#4727): `wanted`, or `Name 2.md`, `Name 3.md` for a Margin note, skipping
    /// files the app didn't write and names the journal holds for other notes. A file already holding exactly this
    /// note is taken over (a pass that stopped after writing it). `keeping` is the note's own current name, which is
    /// always free to it. A file that names this note in its `spoken_margins_note` property is the app's own from a lost
    /// journal (a reinstall, another device): its name is taken, so no copy appears, and the writer then leaves it as it is,
    /// since it can't tell an older copy from one the listener edited. Nil when
    /// nothing may be written: a hub whose name is the listener's note.
    static func freeName(
        wanted: String, markdownDigest: String, noteID: String, clash: Note.Clash, in folder: URL, reserved: Set<String>, keeping: String?
    ) -> (name: String, adoptedDigest: String?)? {
        let marker = ownerMarker(noteID: noteID)
        let reservedKeys = Set(reserved.map(VaultNoteNames.fileKey))
        let stem = wanted.hasSuffix(".md") ? String(wanted.dropLast(3)) : wanted
        let candidates = clash == .skip ? [wanted] : [wanted] + (2...500).map { "\(stem) \($0).md" }
        for candidate in candidates {
            if let keeping, VaultNoteNames.fileKey(candidate) == VaultNoteNames.fileKey(keeping) { return (keeping, nil) }
            if reservedKeys.contains(VaultNoteNames.fileKey(candidate)) { continue }
            let url = folder.appendingPathComponent(candidate)
            // A name iCloud holds as a placeholder (`.Name.md.icloud`) is the listener's note, not downloaded: taken.
            guard SpokenNoteFolderWriter.isTaken(url) else { return (candidate, nil) }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            if ListeningEdition.digest(text) == markdownDigest { return (candidate, nil) }
            if text.components(separatedBy: .newlines).prefix(40).contains(marker) { return (candidate, ListeningEdition.digest(text)) }
        }
        return nil
    }

    /// The property line every linked note carries, naming its writer id, so the app can recognise its own file.
    public static func ownerMarker(noteID: String) -> String {
        "spoken_margins_note: " + MarginNoteFrontmatter.quoted(noteID)
    }

    /// The digest of a file's text, or nil when it is missing or doesn't read as UTF-8.
    static func textDigest(at file: URL) -> String? {
        (try? String(contentsOf: file, encoding: .utf8)).map(ListeningEdition.digest)
    }

    /// The only way the writer removes a file: it is re-read under coordination and removed only when its text still has
    /// `digest`, the app's own bytes the caller read. Missing, unreadable or changed, it stays.
    static func deleteIfUnchanged(_ file: URL, digest: String) {
        #if canImport(Darwin)
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forDeleting, error: &coordinationError) { url in
            if textDigest(at: url) == digest { try? FileManager.default.removeItem(at: url) }
        }
        #else
        if textDigest(at: file) == digest { try? FileManager.default.removeItem(at: file) }
        #endif
    }

    static func requestDownload(of file: URL) {
        #if os(iOS) || os(macOS)
        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
        #endif
    }

    // The folder is usually in another app's container (a vault in Files), reached through a security-scoped URL and
    // written under file coordination. Both exist only on Apple platforms; elsewhere (the host tests on Linux) the
    // folder is plain and the write goes straight through.
    static func beginAccess(to folder: URL) -> Bool {
        #if canImport(Darwin)
        folder.startAccessingSecurityScopedResource()
        #else
        false
        #endif
    }

    static func endAccess(to folder: URL) {
        #if canImport(Darwin)
        folder.stopAccessingSecurityScopedResource()
        #endif
    }

    /// Runs `write` on the file's coordinated URL; returns the coordination error, if it could not be taken.
    static func coordinateWriting(at file: URL, _ write: (URL) -> Void) -> NSError? {
        #if canImport(Darwin)
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError, byAccessor: write)
        return coordinationError
        #else
        write(file)
        return nil
        #endif
    }
}
