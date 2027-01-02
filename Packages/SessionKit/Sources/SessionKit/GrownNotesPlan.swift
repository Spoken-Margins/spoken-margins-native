import Foundation

/// Which Margin goes in which grown note (#6004). Pure: the writer feeds it the journal's records and the item's Margins.
///
/// - A Margin already in a note stays there (rule 8). In a closed note (edited, moved or deleted: the listener's now) a
///   Margin counts as held only if its words were in the last finished write; one that was still "Hear this Margin" goes
///   to the next note when its words arrive.
/// - A note per item: every other Margin goes in the item's open note: the item note, or once that is closed, the newest
///   "– more" note that isn't (rule 6).
/// - A note per Margin: every other Margin gets its own note, plus the item's note as the source note (links on only).
public enum GrownNotesPlan {
    public enum Part: String, Codable, Sendable {
        case item
        case more
        case margin
    }

    /// What the plan needs from one journal record.
    public struct Record: Equatable, Sendable {
        public var noteID: String
        public var part: Part
        /// For `.more`: 1, 2, …
        public var moreIndex: Int?
        /// `GrownMargin.key` of the one Margin a Margin note is for. `holds` and `placeholders` are keys too.
        public var marginID: String?
        public var closed: Bool
        /// Margins whose words were in the last finished write.
        public var holds: [String]
        /// Margins written as "Hear this Margin" in the last finished write.
        public var placeholders: [String]

        public init(
            noteID: String, part: Part, moreIndex: Int? = nil, marginID: String? = nil, closed: Bool = false,
            holds: [String] = [], placeholders: [String] = []
        ) {
            self.noteID = noteID
            self.part = part
            self.moreIndex = moreIndex
            self.marginID = marginID
            self.closed = closed
            self.holds = holds
            self.placeholders = placeholders
        }
    }

    public struct Note: Equatable, Sendable {
        public var noteID: String
        public var part: Part
        public var moreIndex: Int?
        public var marginID: String?
        /// In listening order. For the item note in a note per Margin, the Margins it already held (rule 8); usually none.
        public var margins: [GrownMargin]
        /// The item note written as a source note (a note per Margin).
        public var asSource: Bool
    }

    public static func plan(
        itemID: String, margins: [GrownMargin], records: [Record], shape: GrownNotesShape, linksNotes: Bool
    ) -> [Note] {
        let present = Set(margins.map(\.key))
        // Who already holds each Margin. Closed notes first: a Margin whose words a closed note holds is never written again.
        var holder: [String: String] = [:]
        for record in records where record.closed {
            for id in record.holds where present.contains(id) && holder[id] == nil { holder[id] = record.noteID }
        }
        for record in records where !record.closed {
            for id in record.holds + record.placeholders where present.contains(id) && holder[id] == nil { holder[id] = record.noteID }
        }
        // A closed note's placeholder whose words have now arrived is not held: it goes to the next note. One still
        // without words stays a placeholder in the closed note (its link still works) and waits.
        for record in records where record.closed {
            for id in record.placeholders where present.contains(id) && holder[id] == nil {
                // So does one filed elsewhere in the vault: its words are in the project's note.
                let margin = margins.first { $0.key == id }
                if margin?.usableWords == nil || margin?.filedIn.isEmpty == false { holder[id] = record.noteID }
            }
        }

        // Only this item's own notes grow: a record claimed for a Margin it holds may be another item's (#7232).
        let itemNote = GrownNote.itemNoteID(itemID)
        let chain = records.filter {
            ($0.part == .item && $0.noteID == itemNote) || ($0.part == .more && $0.noteID.hasPrefix(itemNote + ":more:"))
        }
        let itemRecord = chain.first { $0.part == .item }
        // A Margin's notes are found by the Margin they hold: ones written before #7232 keep their old note ids.
        func marginNoteID(_ key: String, later: Bool) -> String {
            records.filter { $0.part == .margin && $0.marginID == key && $0.noteID.hasSuffix(":later") == later }
                .map(\.noteID).min()
                ?? (later ? GrownNote.laterMarginNoteID(key) : GrownNote.marginNoteID(key))
        }
        var openChainID: String
        var openChainIndex: Int?
        if let open = chain.filter({ !$0.closed }).max(by: { ($0.moreIndex ?? 0) < ($1.moreIndex ?? 0) }) {
            openChainID = open.noteID
            openChainIndex = open.part == .more ? open.moreIndex : nil
        } else if chain.isEmpty {
            openChainID = GrownNote.itemNoteID(itemID)
            openChainIndex = nil
        } else {
            let next = (chain.compactMap(\.moreIndex).max() ?? 0) + 1
            openChainID = GrownNote.moreNoteID(itemID, next)
            openChainIndex = next
        }

        let closedIDs0 = Set(records.filter(\.closed).map(\.noteID))
        var assigned: [String: [GrownMargin]] = [:]
        for margin in margins {
            if let noteID = holder[margin.key] {
                assigned[noteID, default: []].append(margin)
                continue
            }
            switch shape {
            case .item:
                assigned[openChainID, default: []].append(margin)
            case .margin:
                // Its own note closed while it still said "Hear this Margin": the words go to a second note (rule 6).
                let own = marginNoteID(margin.key, later: false)
                assigned[closedIDs0.contains(own) ? marginNoteID(margin.key, later: true) : own, default: []].append(margin)
            }
        }

        var notes: [Note] = []
        let closedIDs = Set(records.filter(\.closed).map(\.noteID))
        let knownIDs = Set(records.map(\.noteID))

        // The item's note.
        let itemID0 = GrownNote.itemNoteID(itemID)
        if !closedIDs.contains(itemID0) {
            let held = assigned[itemID0] ?? []
            switch shape {
            case .item:
                // A note whose last Margin was deleted is left alone: nothing to write, no empty note made.
                if !held.isEmpty { notes.append(Note(noteID: itemID0, part: .item, moreIndex: nil, marginID: nil, margins: held, asSource: false)) }
            case .margin:
                let wroteMarginNotes = margins.contains { holder[$0.key] == nil } || records.contains { $0.part == .margin }
                if linksNotes, itemRecord != nil || wroteMarginNotes {
                    notes.append(Note(noteID: itemID0, part: .item, moreIndex: nil, marginID: nil, margins: held, asSource: true))
                } else if !held.isEmpty {
                    notes.append(Note(noteID: itemID0, part: .item, moreIndex: nil, marginID: nil, margins: held, asSource: false))
                }
            }
        }
        // Open "– more" notes, oldest first, and the new one if this pass made it.
        var moreIDs = chain.filter { $0.part == .more && !$0.closed }.sorted { ($0.moreIndex ?? 0) < ($1.moreIndex ?? 0) }
            .map { ($0.noteID, $0.moreIndex ?? 1) }
        if openChainIndex != nil, !knownIDs.contains(openChainID) { moreIDs.append((openChainID, openChainIndex!)) }
        for (noteID, index) in moreIDs {
            let held = assigned[noteID] ?? []
            if !held.isEmpty { notes.append(Note(noteID: noteID, part: .more, moreIndex: index, marginID: nil, margins: held, asSource: false)) }
        }
        // Margin notes, in listening order.
        for margin in margins {
            for noteID in [marginNoteID(margin.key, later: false), marginNoteID(margin.key, later: true)] {
                guard !closedIDs.contains(noteID), let held = assigned[noteID], !held.isEmpty else { continue }
                notes.append(Note(noteID: noteID, part: .margin, moreIndex: nil, marginID: margin.key, margins: held, asSource: false))
            }
        }
        return notes
    }
}
