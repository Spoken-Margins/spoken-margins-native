import Foundation

/// Writes grown notes (#6004) and keeps their record, `GrownNotesJournal.json`, beside today's journal. Its own file,
/// because an older build re-saving today's journal would drop fields it doesn't know.
///
/// The rules it keeps:
/// - A note grows: each new Margin, arrived transcript, correction or deletion rewrites the item's open note (rule 5).
/// - Edited, moved or deleted, a note is the listener's: never written, renamed or recreated again. Margins it doesn't
///   hold go to "– more" notes (rule 6). A file iCloud hasn't downloaded is neither: its download is asked for and the
///   item waits for a later pass.
/// - The whole notes folder missing writes nothing until Try Again (`recreateFolder`).
/// - A name taken by a file the app didn't write takes " 2", " 3" (rule 7). Records go by id, never by file name.
/// - No vault scan: links are by name and nothing else is read but the app's own files (rule 4).
public actor GrownNotesWriter {
    struct Record: Codable, Equatable {
        var noteID: String
        var itemID: String
        var part: GrownNotesPlan.Part
        var moreIndex: Int?
        var marginID: String?
        var fileName: String
        /// False while a note per Margin is named by its place; it is renamed once, if unedited, when its words arrive.
        var nameFromWords: Bool?
        var intended: String
        var previous: String?
        var written: Bool
        var holds: [String]
        var placeholders: [String]
        var closed: Bool

        var planRecord: GrownNotesPlan.Record {
            GrownNotesPlan.Record(
                noteID: noteID, part: part, moreIndex: moreIndex, marginID: marginID, closed: closed, holds: holds,
                placeholders: placeholders
            )
        }
    }

    struct Journal: Codable {
        var version = 1
        var destinations: [String: [String: Record]] = [:]
    }

    public struct Report: Equatable, Sendable {
        /// Notes now holding what they should, written this pass or already current.
        public var saved = 0
        /// Notes closed this pass because the listener edited, moved or deleted them.
        public var closedThisPass = 0
        /// Every closed note of this folder: "1 note you changed was left as is."
        public var closedTotal = 0
        /// Items left for a later pass because a note of theirs is waiting for iCloud to download it.
        public var waitingForDownload = 0
        /// The whole notes folder is missing; nothing was written.
        public var folderMissing = false
        public var failures: [String] = []
        /// Which file holds each Margin written this pass, so Open lands on the right note.
        public var fileByMargin: [String: String] = [:]

        public init() {}
    }

    let journalURL: URL
    public init(journalURL: URL) { self.journalURL = journalURL }

    public static func defaultJournalURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("SpokenMargins/GrownNotesJournal.json")
    }

    func load() throws -> Journal {
        guard FileManager.default.fileExists(atPath: journalURL.path) else { return Journal() }
        return try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journalURL))
    }

    func save(_ journal: Journal) throws {
        try FileManager.default.createDirectory(at: journalURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(journal).write(to: journalURL, options: .atomic)
    }

    /// The status sentence for closed notes, or "" when there are none.
    public static func closedSentence(_ count: Int) -> String {
        switch count {
        case 0: return ""
        case 1: return "1 note you changed was left as is. New Margins go in a note beside it."
        default: return "\(count) notes you changed were left as they are. New Margins go in notes beside them."
        }
    }

    /// The status when the notes folder is gone. `notesFolderName` is the notes folder's own name (the last part of
    /// `notesSubfolder`), never assumed to be "Spoken Margins" (#5551).
    public static func folderMissingLine(folderName: String, notesFolderName: String = NotesPlace.folderName) -> String {
        "Needs attention: the \(notesFolderName) folder isn't in \(folderName)."
    }

    /// Every file name this folder's record holds, written or not: the older-notes rename (#5551) never takes one.
    public func fileNames(of destinationID: String) throws -> Set<String> {
        Set((try load().destinations[destinationID]?.values ?? [:].values).map(\.fileName))
    }

    /// Whether this folder has written anything yet (Screen 2 shows "ready" rather than "It's in…" when it hasn't).
    public func hasWritten(destinationID: String) throws -> Bool {
        try load().destinations[destinationID]?.values.contains { $0.written } ?? false
    }

    /// One Margin a note of this folder holds, and the note's file.
    public struct Held: Equatable, Sendable {
        public var itemID: String
        public var marginID: String
        public var fileName: String
        /// Its words are in the note, not only its "Hear this Margin" line.
        public var holdsWords: Bool

        public init(itemID: String, marginID: String, fileName: String, holdsWords: Bool = true) {
            self.itemID = itemID
            self.marginID = marginID
            self.fileName = fileName
            self.holdsWords = holdsWords
        }
    }

    /// Every Margin this folder's notes hold (#6062): what another folder of the same vault may point at instead of
    /// writing the words again. In a note the listener has changed, only the Margins whose link is still in it.
    public func held(destinationID: String, notesFolder: URL, access: URL) throws -> [Held] {
        let records = try load().destinations[destinationID]?.values.filter(\.written) ?? []
        let granted = AutomaticMarginWriter.beginAccess(to: access)
        defer { if granted { AutomaticMarginWriter.endAccess(to: access) } }
        return records.sorted { $0.noteID < $1.noteID }.flatMap { record -> [Held] in
            let file = notesFolder.appendingPathComponent(record.fileName)
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
            let digest = ListeningEdition.digest(text)
            let still: Set<String>? = digest == record.intended || digest == record.previous ? nil : Set(Self.marginIDs(in: text))
            return (record.holds.map { ($0, true) } + record.placeholders.map { ($0, false) })
                .filter { still?.contains($0.0) ?? true }
                .map { Held(itemID: record.itemID, marginID: $0.0, fileName: record.fileName, holdsWords: $0.1) }
        }
    }

    /// The tags line each of these Margins has in this folder's open notes, by session-scoped id: the line before the
    /// Margin's own link, when it is only tags and note links and isn't the end of its words.
    public func tagLines(of margins: [GrownMargin], destinationID: String, notesFolder: URL, access: URL) throws -> [String: String] {
        guard !margins.isEmpty else { return [:] }
        let records = try load().destinations[destinationID]?.values.filter { $0.written && !$0.closed } ?? []
        let granted = AutomaticMarginWriter.beginAccess(to: access)
        defer { if granted { AutomaticMarginWriter.endAccess(to: access) } }
        let wanted = Set(margins.map(\.id))
        var texts: [String: [[String]]] = [:]
        for record in records.sorted(by: { $0.noteID < $1.noteID }) {
            let held = wanted.intersection(record.holds + record.placeholders)
            guard !held.isEmpty,
                  let text = try? String(contentsOf: notesFolder.appendingPathComponent(record.fileName), encoding: .utf8)
            else { continue }
            let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            for id in held { texts[id, default: []].append(lines) }
        }
        var found: [String: String] = [:]
        for margin in margins {
            let lastWords = margin.usableWords?.components(separatedBy: .newlines).last?.trimmingCharacters(in: .whitespaces)
            for lines in texts[margin.id] ?? [] {
                guard let link = lines.firstIndex(where: { $0.contains("](" + margin.deepLink + ")") }), link > 0 else { continue }
                let line = lines[link - 1].trimmingCharacters(in: .whitespaces)
                if line == lastWords, link < 2 || lines[link - 2].trimmingCharacters(in: .whitespaces) != line { continue }
                guard VaultPick.picks(fromLine: line, vaultKeys: []) != nil else { continue }
                found[Interjection.sessionScopedId(sessionId: margin.sessionId, id: margin.id)] = line
                break
            }
        }
        return found
    }

    /// The file that holds `marginID` in this folder, for "Open in Obsidian" and "Show in Files".
    public func fileName(holding marginID: String, destinationID: String) throws -> String? {
        let records = try load().destinations[destinationID]?.values ?? [:].values
        return records.filter { !$0.closed && ($0.holds + $0.placeholders).contains(marginID) }.first?.fileName
            ?? records.first { ($0.holds + $0.placeholders).contains(marginID) }?.fileName
    }

    /// One pass for one folder. `access` is the folder the listener picked (for its security scope); the notes are
    /// written in `notesFolder` under it.
    public func deliver(
        items: [GrownItem], destination: GrownNotesDestination, access: URL, notesFolder: URL, recreateFolder: Bool = false
    ) throws -> Report {
        var report = Report()
        var journal = try load()
        var records = journal.destinations[destination.id] ?? [:]
        let granted = AutomaticMarginWriter.beginAccess(to: access)
        defer { if granted { AutomaticMarginWriter.endAccess(to: access) } }

        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: notesFolder.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
            // Gone after notes were written: close nothing, write nothing, until Try Again makes it again.
            if records.values.contains(where: \.written), !recreateFolder {
                report.folderMissing = true
                report.closedTotal = records.values.filter(\.closed).count
                return report
            }
            do { try FileManager.default.createDirectory(at: notesFolder, withIntermediateDirectories: true) } catch {
                report.failures.append(error.localizedDescription)
                throw EditionError.invalid(error.localizedDescription)
            }
        }

        for item in items {
            let marginIDs = Set(item.margins.map(\.id))
            func itemRecords() -> [Record] {
                records.values.filter { $0.itemID == item.id || !marginIDs.isDisjoint(with: $0.holds + $0.placeholders) }
                    .sorted { $0.noteID < $1.noteID }
            }
            // Edited, moved or deleted since the app wrote it: it is the listener's now.
            var waiting = false
            for record in itemRecords() where record.written && !record.closed {
                let file = notesFolder.appendingPathComponent(record.fileName)
                if !FileManager.default.fileExists(atPath: file.path) {
                    if SpokenNoteFolderWriter.isTaken(file) {
                        AutomaticMarginWriter.requestDownload(of: file)
                        waiting = true
                        break
                    }
                    records[record.noteID]?.closed = true
                    report.closedThisPass += 1
                    continue
                }
                let current = AutomaticMarginWriter.textDigest(at: file)
                if current == nil || (current != record.intended && current != record.previous) {
                    records[record.noteID]?.closed = true
                    report.closedThisPass += 1
                }
            }
            if waiting {
                report.waitingForDownload += 1
                continue
            }
            // When a note's name holds one of the app's own notes from a lost record (rule 10), it is taken as closed,
            // holding its Margins, and the rest of the round stops: that plan still put those Margins in other notes. The
            // plan is made again around it, until a round adopts nothing. Each adoption adds a record, so it ends.
            for _ in 0...(item.margins.count + 1) {
                let planned = GrownNotesPlan.plan(
                    itemID: item.id, margins: item.margins, records: itemRecords().map(\.planRecord), shape: destination.shape,
                    linksNotes: destination.linksNotes
                )
                var adopted = false
                // A source note lists the Margin notes, so it is written after them (#5552). A lost record's note under
                // its name is still taken over first, or the Margins it holds would be written again (rule 10).
                if let source = planned.first(where: \.asSource), records[source.noteID] == nil,
                   adopt(source, item: item, folder: notesFolder, records: &records) {
                    continue
                }
                for note in planned.filter({ !$0.asSource }) + planned.filter(\.asSource) {
                    do {
                        let outcome = try write(note, item: item, destination: destination, folder: notesFolder, records: &records, journal: &journal, report: &report)
                        if outcome == .adopted {
                            adopted = true
                            break
                        }
                    } catch {
                        report.failures.append(error.localizedDescription)
                    }
                }
                if !adopted { break }
            }
        }
        journal.destinations[destination.id] = records
        try save(journal)
        report.closedTotal = records.values.filter(\.closed).count
        if let first = report.failures.first, report.saved == 0 {
            throw EditionError.invalid(first)
        }
        return report
    }

    enum WriteOutcome: Equatable {
        case done
        /// The note's name held the app's own file from a lost record; it was taken as closed and nothing was written.
        case adopted
        /// A source note whose name is the listener's note: the Margin notes link to theirs, so none is written.
        case linksToListenersNote
    }

    @discardableResult
    private func write(
        _ note: GrownNotesPlan.Note, item: GrownItem, destination: GrownNotesDestination, folder: URL,
        records: inout [String: Record], journal: inout Journal, report: inout Report
    ) throws -> WriteOutcome {
        let markdown: String
        let stem: String
        var fromWords: Bool?
        switch note.part {
        case .item:
            markdown = note.asSource
                ? GrownNote.sourceNote(
                    item: item, holding: note.margins, listing: Self.listing(item: item, records: records, folder: folder),
                    linksNotes: destination.linksNotes)
                : GrownNote.itemNote(item: item, margins: note.margins, linksNotes: destination.linksNotes)
            stem = GrownNote.itemStem(title: item.title)
        case .more:
            let n = note.moreIndex ?? 1
            markdown = GrownNote.itemNote(item: item, margins: note.margins, linksNotes: destination.linksNotes, more: n)
            stem = GrownNote.moreStem(title: item.title, n: n)
        case .margin:
            guard let margin = note.margins.first else { return .done }
            markdown = GrownNote.marginNote(
                item: item, margin: margin, linksNotes: destination.linksNotes, includesContext: destination.includesContext
            )
            let named = GrownNote.marginStem(title: item.title, margin: margin)
            stem = named.stem
            fromWords = named.fromWords
        }
        let digest = ListeningEdition.digest(markdown)
        var record = records[note.noteID]
        var renamingFrom: (name: String, digest: String)?
        if let existing = record, existing.nameFromWords == false, fromWords == true, existing.written {
            // Named by its place until its words came; renamed once now, since it is unedited (it isn't closed).
            renamingFrom = (existing.fileName, existing.intended)
            record?.fileName = try freeName(stem: stem, noteID: note.noteID, digest: digest, folder: folder, records: records, keeping: nil)
            record?.nameFromWords = true
        }
        if record == nil {
            let plain = folder.appendingPathComponent(stem + ".md")
            if SpokenNoteFolderWriter.isTaken(plain), let text = try? String(contentsOf: plain, encoding: .utf8),
               ListeningEdition.digest(text) != digest {
                if Self.ownerID(in: text) == note.noteID {
                    records[note.noteID] = Self.adoptedRecord(note, item: item, stem: stem, text: text)
                    return .adopted
                }
                if note.asSource {
                    // Rule 7: a source note never takes " 2". The listener's note of that name is the one the Margin notes
                    // link to, so none is written.
                    return .linksToListenersNote
                }
            }
            let name = try freeName(stem: stem, noteID: note.noteID, digest: digest, folder: folder, records: records, keeping: nil)
            record = Record(
                noteID: note.noteID, itemID: item.id, part: note.part, moreIndex: note.moreIndex, marginID: note.marginID,
                fileName: name, nameFromWords: fromWords, intended: digest, previous: nil, written: false, holds: [], placeholders: [],
                closed: false
            )
        }
        guard var entry = record else { return .done }
        let file = folder.appendingPathComponent(entry.fileName)
        // A note holds a Margin's words only when they are in it: not while it says where the Margin was filed instead.
        let holds = note.margins.filter { $0.usableWords != nil && $0.filedIn.isEmpty }.map(\.id)
        let placeholders = note.margins.filter { $0.usableWords == nil || !$0.filedIn.isEmpty }.map(\.id)

        var writeError: Error?
        var skipped = false
        let coordinationError = AutomaticMarginWriter.coordinateWriting(at: file) { coordinated in
            do {
                let current = AutomaticMarginWriter.textDigest(at: coordinated)
                let exists = SpokenNoteFolderWriter.isTaken(coordinated)
                if current == digest {
                    if entry.written, entry.intended == digest, entry.holds == holds, entry.placeholders == placeholders {
                        return // Already current: nothing to write or record.
                    }
                    entry.previous = entry.written ? entry.intended : current
                    entry.intended = digest
                    entry.written = true
                } else if entry.written, exists, current == nil || (current != entry.intended && current != entry.previous) {
                    // Changed since this pass looked (an edit, or iCloud bringing another phone's copy): it is theirs.
                    entry.closed = true
                    records[entry.noteID] = entry
                    skipped = true
                    return
                } else if !entry.written, exists {
                    // A file appeared under the free name since it was chosen: never written over. The next pass picks
                    // another name.
                    skipped = true
                    return
                } else {
                    // Saved before the write: a write stopped halfway finishes on the next pass with no copy, because
                    // either the old bytes (`previous`) or the new ones (`intended`) are the app's own.
                    entry.previous = entry.written ? entry.intended : nil
                    entry.intended = digest
                    records[entry.noteID] = entry
                    journal.destinations[destination.id] = records
                    try self.save(journal)
                    try Data(markdown.utf8).write(to: coordinated, options: .atomic)
                    entry.written = true
                }
                entry.holds = holds
                entry.placeholders = placeholders
                // Saved with the pass's journal at its end; only the write itself saves before (above).
                records[entry.noteID] = entry
            } catch { writeError = error }
        }
        if let error = coordinationError ?? writeError { throw error }
        if skipped {
            if records[entry.noteID]?.closed == true { report.closedThisPass += 1 }
            return .done
        }
        if let renamingFrom {
            AutomaticMarginWriter.deleteIfUnchanged(folder.appendingPathComponent(renamingFrom.name), digest: renamingFrom.digest)
        }
        report.saved += 1
        for id in holds + placeholders { report.fileByMargin[id] = entry.fileName }
        return .done
    }

    /// The app's own note from a lost record (a folder removed and added again, a reinstall): it can't be told from one
    /// the listener edited, so it is closed, holding the Margins it names. No copy (rule 10).
    static func adoptedRecord(_ note: GrownNotesPlan.Note, item: GrownItem, stem: String, text: String) -> Record {
        Record(
            noteID: note.noteID, itemID: item.id, part: note.part, moreIndex: note.moreIndex, marginID: note.marginID,
            fileName: stem + ".md", nameFromWords: true, intended: ListeningEdition.digest(text), previous: nil,
            written: true, holds: marginIDs(in: text), placeholders: [], closed: true
        )
    }

    private func adopt(_ note: GrownNotesPlan.Note, item: GrownItem, folder: URL, records: inout [String: Record]) -> Bool {
        let stem = GrownNote.itemStem(title: item.title)
        let plain = folder.appendingPathComponent(stem + ".md")
        guard SpokenNoteFolderWriter.isTaken(plain), let text = try? String(contentsOf: plain, encoding: .utf8),
              Self.ownerID(in: text) == note.noteID else { return false }
        records[note.noteID] = Self.adoptedRecord(note, item: item, stem: stem, text: text)
        return true
    }

    /// The item's Margin notes that are on disk, in listening order: the open one of a Margin with two.
    static func listing(item: GrownItem, records: [String: Record], folder: URL) -> [GrownNote.ListEntry] {
        item.margins.compactMap { margin in
            let own = records.values
                .filter { $0.part == .margin && $0.marginID == margin.id && $0.written }
                .filter { SpokenNoteFolderWriter.isTaken(folder.appendingPathComponent($0.fileName)) }
                .sorted { ($0.closed ? 1 : 0, $1.noteID) < ($1.closed ? 1 : 0, $0.noteID) }
                .first
            return own.map { GrownNote.ListEntry(stem: String($0.fileName.dropLast(3)), margin: margin) }
        }
    }

    /// The first free name for a note: `stem.md`, then `stem 2.md`, … skipping names another record of this folder
    /// holds and files the app didn't write. A file that already holds exactly this note is taken over (a pass stopped
    /// after writing it). A file naming this note in its `spoken_margins_note` property is skipped here: `write` has
    /// already taken the plain name's one as closed (a lost record), so another such file is never written over.
    func freeName(stem: String, noteID: String, digest: String, folder: URL, records: [String: Record], keeping: String?) throws -> String {
        let reserved = Set(records.values.filter { $0.noteID != noteID }.map { VaultNoteNames.fileKey($0.fileName) })
        let marker = AutomaticMarginWriter.ownerMarker(noteID: noteID)
        for candidate in [stem + ".md"] + (2...500).map({ "\(stem) \($0).md" }) {
            if reserved.contains(VaultNoteNames.fileKey(candidate)) { continue }
            let url = folder.appendingPathComponent(candidate)
            guard SpokenNoteFolderWriter.isTaken(url) else { return candidate }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            if ListeningEdition.digest(text) == digest { return candidate }
            if text.components(separatedBy: .newlines).prefix(20).contains(marker) { continue }
        }
        throw EditionError.invalid("No free name for \(stem) in \(folder.lastPathComponent).")
    }

    /// Whether `notesFolder` holds any file this folder's record names (rule 9's "holds any of this destination's
    /// files"). Checks those names only: nothing is listed or read.
    public func holdsFiles(of destinationID: String, in notesFolder: URL, access: URL) throws -> Bool {
        let records = try load().destinations[destinationID]?.values.filter(\.written) ?? []
        let granted = AutomaticMarginWriter.beginAccess(to: access)
        defer { if granted { AutomaticMarginWriter.endAccess(to: access) } }
        return records.contains { SpokenNoteFolderWriter.isTaken(notesFolder.appendingPathComponent($0.fileName)) }
    }

    /// Whether `folder` holds one of this folder's own notes, not just a file by the same name (#5551, Choose It Again):
    /// a file named in the record that still has the bytes the app wrote, or that names its note in `spoken_margins_note`
    /// (kept through the listener's edits). A listener's own note sharing a name with one of these never counts.
    public func holdsOwnFiles(of destinationID: String, in folder: URL, access: URL) throws -> Bool {
        let records = try load().destinations[destinationID]?.values.filter(\.written) ?? []
        let granted = AutomaticMarginWriter.beginAccess(to: access)
        defer { if granted { AutomaticMarginWriter.endAccess(to: access) } }
        return records.contains { record in
            guard let text = try? String(contentsOf: folder.appendingPathComponent(record.fileName), encoding: .utf8) else { return false }
            let digest = ListeningEdition.digest(text)
            if digest == record.intended || digest == record.previous { return true }
            return text.components(separatedBy: .newlines).prefix(40).contains(AutomaticMarginWriter.ownerMarker(noteID: record.noteID))
        }
    }

    /// Change Folder into a folder holding none of this folder's notes (rule 9): its record starts afresh, so every
    /// Margin it covers is written there. Files in the old folder stay where they are.
    public func forget(destinationID: String) throws {
        var journal = try load()
        guard journal.destinations.removeValue(forKey: destinationID) != nil else { return }
        try save(journal)
    }

    /// Screen 2's first choice (rule 8's one exception). Choosing a note per Margin seconds after the first note was
    /// written: the item note, if unchanged, gives its Margins up, and is rewritten as the source note (links on) or
    /// removed (links off). If it has changed, it stays as it is, closed, still holding the first Margin.
    public func applyFirstChoice(_ shape: GrownNotesShape, destination: GrownNotesDestination, access: URL, notesFolder: URL) throws {
        guard shape == .margin else { return }
        var journal = try load()
        var records = journal.destinations[destination.id] ?? [:]
        let granted = AutomaticMarginWriter.beginAccess(to: access)
        defer { if granted { AutomaticMarginWriter.endAccess(to: access) } }
        for record in records.values where record.part == .item && record.written && !record.closed {
            let file = notesFolder.appendingPathComponent(record.fileName)
            let current = AutomaticMarginWriter.textDigest(at: file)
            guard current == record.intended else {
                records[record.noteID]?.closed = true
                continue
            }
            if destination.linksNotes {
                records[record.noteID]?.holds = []
                records[record.noteID]?.placeholders = []
            } else {
                AutomaticMarginWriter.deleteIfUnchanged(file, digest: record.intended)
                if AutomaticMarginWriter.textDigest(at: file) == nil { records[record.noteID] = nil }
            }
        }
        journal.destinations[destination.id] = records
        try save(journal)
    }

    /// Rule 10: a reinstall, a lost record, or an older folder switched over. Files carrying `spoken_margins_note` that
    /// this record doesn't know are taken as closed, holding the Margins their links name, so nothing is copied.
    public func adopt(notesFolder: URL, access: URL, destinationID: String) throws {
        var journal = try load()
        var records = journal.destinations[destinationID] ?? [:]
        let granted = AutomaticMarginWriter.beginAccess(to: access)
        defer { if granted { AutomaticMarginWriter.endAccess(to: access) } }
        let known = Set(records.values.map { VaultNoteNames.fileKey($0.fileName) })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: notesFolder.path)) ?? []
        for name in names where name.hasSuffix(".md") && !name.hasPrefix(".") && !known.contains(VaultNoteNames.fileKey(name)) {
            guard let text = try? String(contentsOf: notesFolder.appendingPathComponent(name), encoding: .utf8),
                  let noteID = Self.ownerID(in: text), records[noteID] == nil else { continue }
            let held = Self.marginIDs(in: text)
            let itemID = noteID.hasPrefix("grown:item:") ? String(noteID.dropFirst("grown:item:".count).split(separator: ":").first ?? "") : ""
            let part: GrownNotesPlan.Part = noteID.contains(":more:") ? .more : (noteID.hasPrefix("grown:item:") ? .item : .margin)
            let moreIndex = noteID.contains(":more:") ? Int(noteID.split(separator: ":").last ?? "") : nil
            records[noteID] = Record(
                noteID: noteID, itemID: itemID, part: part, moreIndex: moreIndex, marginID: nil, fileName: name, nameFromWords: true,
                intended: ListeningEdition.digest(text), previous: nil, written: true, holds: held, placeholders: [], closed: true
            )
        }
        journal.destinations[destinationID] = records
        try save(journal)
    }

    static func ownerID(in text: String) -> String? {
        for line in text.components(separatedBy: .newlines).prefix(40) where line.hasPrefix("spoken_margins_note: ") {
            var value = String(line.dropFirst("spoken_margins_note: ".count)).trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 { value = String(value.dropFirst().dropLast()) }
            value = value.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
            return value.isEmpty ? nil : value
        }
        return nil
    }

    /// Every Margin id named by a `spokenmargins://margin?…&margin=<id>` link in the text, in order, once each.
    static func marginIDs(in text: String) -> [String] {
        var found: [String] = []
        var rest = Substring(text)
        while let range = rest.range(of: "spokenmargins://margin?") {
            let tail = rest[range.upperBound...]
            let end = tail.firstIndex { $0 == ")" || $0 == " " || $0 == "\n" || $0 == ">" } ?? tail.endIndex
            if let url = URL(string: "spokenmargins://margin?" + tail[..<end]), let link = MarginDeepLink(url: url),
               !found.contains(link.marginId) {
                found.append(link.marginId)
            }
            rest = tail[end...]
        }
        return found
    }
}
