import Foundation

/// The names an older notes folder (set up before #6004) gives its notes, shortened for the folder page (#5551).
public enum OlderNoteName {
    /// `Margin-3fa94c2e…9d81.md`: the first 8 and last 4 characters of the digest a per-Margin note is named by.
    public static func short(marginNoteDigest digest: String) -> String {
        guard digest.count > 12 else { return "Margin-\(digest).md" }
        return "Margin-\(digest.prefix(8))…\(digest.suffix(4)).md"
    }

    /// `Margin-3fa94c2e…9d81.md` for a full `Margin-<digest>.md` name; any other name comes back as it is.
    public static func short(fileName: String) -> String {
        guard fileName.hasPrefix("Margin-"), fileName.hasSuffix(".md") else { return fileName }
        return short(marginNoteDigest: String(fileName.dropFirst("Margin-".count).dropLast(".md".count)))
    }
}

/// How many of an older folder's `Margin-<digest>.md` notes can take readable names (#5551).
public struct OlderNotesCount: Equatable, Sendable {
    /// Unedited notes the app wrote, whose Margin still exists.
    public var renamable: Int
    /// Notes the listener changed: never moved.
    public var edited: Int
    /// The first renamable note by its old name, and the name it would take.
    public var example: Example?

    public struct Example: Equatable, Sendable {
        public var old: String
        public var new: String
        public init(old: String, new: String) { self.old = old; self.new = new }
    }

    public init(renamable: Int = 0, edited: Int = 0, example: Example? = nil) {
        self.renamable = renamable; self.edited = edited; self.example = example
    }
}

/// What one "Rename N Notes" did.
public struct OlderNotesRenameResult: Equatable, Sendable {
    public var renamed: Int
    /// Notes the listener changed, found now and left with their names.
    public var kept: Int
    /// Notes that couldn't be moved, with a line for the listener. They stay renamable next visit.
    public var failed: [Failure]

    public struct Failure: Equatable, Sendable {
        public var name: String
        public var message: String
        public init(name: String, message: String) { self.name = name; self.message = message }
    }

    public init(renamed: Int = 0, kept: Int = 0, failed: [Failure] = []) {
        self.renamed = renamed; self.kept = kept; self.failed = failed
    }
}

/// Gives an older folder's Margin notes readable names, once the folder has switched to the new notes (#5551).
///
/// Only a plain per-Margin note the old writer made (`Margin-<digest>.md`, its journal entry naming no file and no
/// linked style) is moved, and only while it still holds exactly the bytes the journal says the app wrote: the writer's
/// own test. Edited notes, item notes, the test note, linked notes and notes of a Margin since deleted stay as they are.
/// A move keeps the bytes; nothing is copied or deleted. A name already holding any file is never taken.
public struct OlderNotesRenamer: Sendable {
    /// A Margin as its readable name needs it: its item's title and the Margin.
    public struct Margin: Equatable, Sendable {
        public var title: String
        public var margin: GrownMargin
        public init(title: String, margin: GrownMargin) { self.title = title; self.margin = margin }
    }

    /// The key a Margin note was journalled under: the digest of `<session id>:<margin id>`.
    public static func noteDigest(sessionID: String, marginID: String) -> String {
        ListeningEdition.digest(sessionID + ":" + marginID)
    }

    let journal: AutomaticMarginWriter
    let grownWriter: GrownNotesWriter
    let destinationID: String
    let notesFolder: URL
    let access: URL
    /// By `noteDigest(sessionID:marginID:)`.
    let margins: [String: Margin]

    public init(
        journal: AutomaticMarginWriter, grownWriter: GrownNotesWriter, destinationID: String, notesFolder: URL, access: URL,
        margins: [String: Margin]
    ) {
        self.journal = journal
        self.grownWriter = grownWriter
        self.destinationID = destinationID
        self.notesFolder = notesFolder
        self.access = access
        self.margins = margins
    }

    struct Move: Equatable {
        var noteDigest: String
        var old: String
        var new: String
        /// The app's bytes the file was read with.
        var digest: String
    }

    struct Plan {
        var moves: [Move] = []
        var edited = 0
    }

    public func count() async throws -> OlderNotesCount {
        let plan = try await makePlan()
        return OlderNotesCount(
            renamable: plan.moves.count, edited: plan.edited,
            example: plan.moves.first.map { OlderNotesCount.Example(old: $0.old, new: $0.new) }
        )
    }

    /// Re-reads everything, then moves each file. The journal is saved every `saveEvery` moves and at the end, so a stop
    /// between saves leaves those files under their new names with no entry naming them: they drop out of the next
    /// count, and no copy is ever made.
    public func rename(saveEvery: Int = 25) async throws -> OlderNotesRenameResult {
        let plan = try await makePlan()
        var result = OlderNotesRenameResult(kept: plan.edited)
        var pending: [String: String] = [:]
        let granted = AutomaticMarginWriter.beginAccess(to: access)
        defer { if granted { AutomaticMarginWriter.endAccess(to: access) } }
        for move in plan.moves {
            try Task.checkCancellation()
            let from = notesFolder.appendingPathComponent(move.old)
            let to = notesFolder.appendingPathComponent(move.new)
            switch Self.move(from, to: to, digest: move.digest) {
            case .moved:
                result.renamed += 1
                pending[move.noteDigest] = move.new
                if pending.count >= max(saveEvery, 1) {
                    try await journal.setFileNames(pending, destinationID: destinationID)
                    pending = [:]
                }
            case .changed:
                result.kept += 1
            case .skipped:
                break
            case .failed(let error):
                result.failed.append(.init(name: move.old, message: ListenerErrorText.message(for: error)))
            }
        }
        try await journal.setFileNames(pending, destinationID: destinationID)
        return result
    }

    func makePlan() async throws -> Plan {
        let entries = try await journal.entries(forDestination: destinationID)
        var taken = Set(try await grownWriter.fileNames(of: destinationID).map(VaultNoteNames.fileKey))
        let granted = AutomaticMarginWriter.beginAccess(to: access)
        defer { if granted { AutomaticMarginWriter.endAccess(to: access) } }
        var plan = Plan()
        let candidates = entries
            .filter { $0.fileName == nil && $0.nameStyle == nil }
            .compactMap { entry in margins[entry.noteDigest].map { (entry, $0) } }
            .sorted { $0.0.currentName < $1.0.currentName }
        for (entry, margin) in candidates {
            let file = notesFolder.appendingPathComponent(entry.currentName)
            guard FileManager.default.fileExists(atPath: file.path) else {
                // In iCloud and not downloaded: asked for now, counted once it is here.
                if SpokenNoteFolderWriter.isTaken(file) { AutomaticMarginWriter.requestDownload(of: file) }
                continue
            }
            guard let digest = AutomaticMarginWriter.textDigest(at: file),
                  digest == entry.intended || digest == entry.previous
            else { plan.edited += 1; continue }
            let stem = GrownNote.marginStem(title: margin.title, margin: margin.margin).stem
            guard let name = Self.freeName(stem: stem, in: notesFolder, taken: taken) else { continue }
            taken.insert(VaultNoteNames.fileKey(name))
            plan.moves.append(Move(noteDigest: entry.noteDigest, old: entry.currentName, new: name, digest: digest))
        }
        return plan
    }

    /// `stem.md`, then `stem 2.md`, `stem 3.md`: the first name no file holds and no record or earlier move has taken.
    static func freeName(stem: String, in folder: URL, taken: Set<String>) -> String? {
        for candidate in [stem + ".md"] + (2...500).map({ "\(stem) \($0).md" }) {
            if taken.contains(VaultNoteNames.fileKey(candidate)) { continue }
            if SpokenNoteFolderWriter.isTaken(folder.appendingPathComponent(candidate)) { continue }
            return candidate
        }
        return nil
    }

    enum MoveOutcome {
        case moved
        /// The file no longer holds the app's bytes: the listener changed it since it was counted.
        case changed
        /// Gone, or its new name was taken since: left for the next visit.
        case skipped
        case failed(Error)
    }

    /// One coordinated move, re-checked inside the coordination: the file still holds `digest` and nothing holds the
    /// new name.
    static func move(_ from: URL, to: URL, digest: String) -> MoveOutcome {
        var outcome = MoveOutcome.skipped
        func attempt(_ source: URL, _ target: URL) {
            guard FileManager.default.fileExists(atPath: source.path) else { outcome = .skipped; return }
            guard AutomaticMarginWriter.textDigest(at: source) == digest else { outcome = .changed; return }
            guard !SpokenNoteFolderWriter.isTaken(target) else { outcome = .skipped; return }
            do { try FileManager.default.moveItem(at: source, to: target); outcome = .moved } catch { outcome = .failed(error) }
        }
        #if canImport(Darwin)
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?
        coordinator.coordinate(
            writingItemAt: from, options: .forMoving, writingItemAt: to, options: .forReplacing, error: &coordinationError
        ) { source, target in
            attempt(source, target)
            if case .moved = outcome { coordinator.item(at: source, didMoveTo: target) }
        }
        if let coordinationError { return .failed(coordinationError) }
        #else
        attempt(from, to)
        #endif
        return outcome
    }
}

/// An older per-source folder switching over (#5551): which Margins it still owes.
public enum OlderFolderSwitch {
    /// The ids of the Margins this folder never wrote and would have: an older per-source folder wrote only sources
    /// finished from `itemNotesSince` on, so a source with no item note in its journal still owes its Margins. Left out:
    /// a source finished before `itemNotesSince` (turning per-source on never wrote those), and any Margin the journal
    /// holds a per-Margin note for (written before the folder went per-source), so no Margin lands in two notes.
    /// `journalDigests` are the folder's journal keys; `completedAt` is each item's `sourceCompletedAt`.
    public static func earlierMargins(
        items: [GrownItem], completedAt: [String: Date], itemNotesSince: Date?, journalDigests: Set<String>
    ) -> [String] {
        items.flatMap { item -> [String] in
            if journalDigests.contains(ListeningEdition.digest(ItemMarginNote.noteID(itemId: item.id))) { return [] }
            if let itemNotesSince, let completed = completedAt[item.id], completed < itemNotesSince { return [] }
            return item.margins
                .filter { !journalDigests.contains(OlderNotesRenamer.noteDigest(sessionID: $0.sessionId, marginID: $0.id)) }
                .map(\.key)
        }
    }
}
