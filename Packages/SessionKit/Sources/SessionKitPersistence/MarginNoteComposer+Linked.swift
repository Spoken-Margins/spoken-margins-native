import Foundation
import SessionKit

/// "Link notes for Obsidian" (#4727): the notes-folder pass that writes linked notes.
extension MarginNoteComposer {
    /// What a linked pass needs beyond the Library: the writer's names, the listener's own notes, and the people found
    /// on the last full pass.
    public struct LinkInput: Sendable {
        public var state: AutomaticMarginWriter.LinkState
        /// The listener's own notes in the folder, from the last scan.
        public var index: VaultNoteIndex
        /// The people found on the last full pass; a full pass, or a pass with none, finds them again.
        public var people: VaultPeople?
        public var nameFinder: any VaultNameFinding

        public init(
            state: AutomaticMarginWriter.LinkState, index: VaultNoteIndex, people: VaultPeople? = nil,
            nameFinder: any VaultNameFinding = OnDeviceNameFinder()
        ) {
            self.state = state
            self.index = index
            self.people = people
            self.nameFinder = nameFinder
        }
    }

    /// The words names are found in: the cleaned text, falling back to the original (the text a note shows by default).
    static func nameText(_ margin: Interjection) -> String {
        let cleaned = margin.cleanedTranscript ?? ""
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (margin.transcript ?? "") : cleaned
    }

    static func linkedNotes(
        sessions: [Session], fullPass: Bool, shape: MarginNotesShape, completedSince: Date?,
        content: MarginNoteContent, link: LinkInput, store: SQLiteSessionStore, engine: SessionEngine
    ) throws -> Composed {
        // Someone else's paper (#5603) never reaches the notes folder: not its Margins, its source hub, or its names.
        let libraryItems = try store.listItems()
        let keptOut = Set(libraryItems.filter(\.isKeptOutOfNotes).map(\.id))
        // 1. People across the whole Library: on a full pass, or when nothing was kept from one.
        var people = link.people
        var foundPeople: VaultPeople?
        if fullPass || people == nil {
            var mentions: [[VaultName]] = []
            for session in try store.loadSessions() where !keptOut.contains(session.itemId) {
                try Task.checkCancellation()
                // Only Margins this destination writes count toward a person note.
                for margin in try store.loadInterjections(sessionId: session.id) where margin.status == "active" {
                    if content.scope == .starred, margin.isStarredForSharing != true { continue }
                    mentions.append(link.nameFinder.names(in: nameText(margin)))
                }
            }
            people = VaultPeople.build(mentions: mentions)
            foundPeople = people
        }
        let directory = people ?? VaultPeople()
        // A name gets a link when the listener has a note for it, or asked for person notes and it is mentioned enough.
        let linked = directory.entries.filter { entry in
            ([entry.name] + entry.aliases).contains { link.index.stem(matching: $0) != nil }
                || (content.createsPersonNotes && entry.marginCount >= VaultPeople.minimumMargins)
        }

        // 2. Names for every source that has a Margin, decided Library-wide.
        let itemIdsWithMargins = Set(try store.loadActiveMarginCountsByItem().filter { $0.value > 0 }.keys)
        let items = libraryItems.filter {
            itemIdsWithMargins.contains($0.id) && $0.deletedAt == nil && !keptOut.contains($0.id)
        }
        let itemsById = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func publisher(_ item: Item) -> String? {
            VaultNoteNames.publisher(showTitle: item.showTitle, sourceTitle: item.sourceTitle, externalReference: item.externalReference)
        }
        let hubs = VaultHubNames.allocate(
            items: items.map { VaultHubNames.Source(id: $0.id, title: $0.title, publisher: publisher($0), createdAt: $0.createdAt) },
            people: linked, existing: link.index, pinned: link.state.pinnedName(noteID:), reserved: link.state.reserved,
            itemNotesHoldMargins: shape == .itemOnCompletion, own: link.state.ownName(noteID:)
        )
        func personStem(for text: String) -> String? {
            for name in link.nameFinder.names(in: text) {
                guard let entry = directory.entry(for: name) else { continue }
                if let hub = hubs.people[VaultNoteNames.matchKey(VaultNoteNames.stem(entry.name))] { return hub.stem }
            }
            return nil
        }

        // 3. Margin or source notes for the sessions in scope.
        var contentNotes: [Note] = []
        var touchedItems: [String] = []
        var touchedPeople: Set<String> = []
        func touch(_ itemId: String) { if !touchedItems.contains(itemId) { touchedItems.append(itemId) } }
        switch shape {
        case .eachMargin:
            for session in sessions {
                try Task.checkCancellation()
                guard let item = itemsById[session.itemId], let hub = hubs.items[item.id] else { continue }
                for margin in try store.loadInterjections(sessionId: session.id) where margin.status == "active" {
                    if content.scope == .starred, margin.isStarredForSharing != true { continue }
                    guard SessionExportMarkdownRenderer.writesMarginNote(
                        captureKind: margin.captureKind, text: margin.cleanedTranscript ?? margin.transcript
                    ) else { continue }
                    var export = try engine.buildExport(options: .marginNote(sessionId: session.id, marginId: margin.id))
                    Self.shape(&export, for: margin, content: content)
                    let person = personStem(for: nameText(margin))
                    let noteID = session.id + ":" + margin.id
                    guard let rendered = LinkedMarginNote.margin(
                        export: export, createdAt: margin.recordedAt(in: session), noteID: noteID, sourceStem: hub.stem, person: person
                    ) else { continue }
                    if let person { touchedPeople.insert(person) }
                    touch(item.id)
                    contentNotes.append(Note(
                        id: noteID, markdown: rendered.markdown, fileName: rendered.fileName, nameStyle: rendered.nameStyle
                    ))
                }
            }
        case .itemOnCompletion:
            var seen: Set<String> = []
            for session in sessions where seen.insert(session.itemId).inserted {
                try Task.checkCancellation()
                guard let item = itemsById[session.itemId], let hub = hubs.items[item.id],
                      let completedAt = item.sourceCompletedAt, completedSince.map({ completedAt >= $0 }) ?? true
                else { continue }
                let itemSessions = try store.loadSessions(itemId: item.id).sorted {
                    ($0.createdAt ?? .distantPast, $0.id) < ($1.createdAt ?? .distantPast, $1.id)
                }
                var margins: [(margin: ExportInterjection, person: String?)] = []
                var stanceLines: [String: String] = [:]
                var exportItem: ExportItem?
                for itemSession in itemSessions {
                    let export = ItemMarginNote.inListeningOrder(try engine.buildExport(options: itemNoteOptions(sessionId: itemSession.id)))
                    exportItem = exportItem ?? export.item
                    let byId = Dictionary(export.interjections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    for entry in export.timeline where entry.type == "interjection" {
                        guard let id = entry.interjectionId, let margin = byId[id],
                              margin.targetType == InterjectionTargetType.item.rawValue,
                              SessionExportMarkdownRenderer.writesMarginNote(captureKind: margin.captureKind, text: margin.transcript)
                        else { continue }
                        let person = personStem(for: margin.transcript ?? "")
                        if let person { touchedPeople.insert(person) }
                        margins.append((margin, person))
                        // The listener's own stance on a mark they answered (#6854): their notes only, never a packet.
                        if let stance = try store.loadInterjection(id: id, sessionId: itemSession.id)?.mark?.stance {
                            stanceLines[id] = "Stance: \(stance.title)"
                        }
                    }
                }
                guard let exportItem, !margins.isEmpty else { continue }
                touch(item.id)
                contentNotes.append(Note(
                    id: hub.noteID,
                    markdown: LinkedMarginNote.source(
                        itemID: item.id, title: exportItem.title, externalReference: exportItem.externalReference,
                        author: exportItem.author, noteID: hub.noteID, stem: hub.stem,
                        publisherStem: publisher(item).flatMap { hubs.publishers[VaultNoteNames.matchKey($0)]?.stem },
                        margins: margins, completedAt: completedAt, stanceLines: stanceLines
                    ),
                    fileName: hub.stem + ".md", nameStyle: AutomaticMarginWriter.linkedStyle, clash: .skip
                ))
            }
        }

        // 4. The hubs those notes link to, written first so a Margin note never takes a hub's name.
        var hubNotes: [Note] = []
        var publishersWritten: Set<String> = []
        for itemId in touchedItems {
            guard let item = itemsById[itemId] else { continue }
            let publisherHub = publisher(item).flatMap { hubs.publishers[VaultNoteNames.matchKey($0)] }
            if shape == .eachMargin, let hub = hubs.items[itemId], hub.writes {
                // The author as exports write it: trimmed, and none when blank.
                let author = item.author.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
                hubNotes.append(Note(
                    id: hub.noteID,
                    markdown: LinkedMarginNote.source(
                        itemID: item.id, title: item.title,
                        externalReference: AutomaticSourceAccess.sendableLink(item.externalReference, of: item), author: author,
                        noteID: hub.noteID, stem: hub.stem, publisherStem: publisherHub?.stem
                    ),
                    fileName: hub.stem + ".md", nameStyle: AutomaticMarginWriter.linkedStyle, clash: .skip, counts: false
                ))
            }
            if let publisherHub, publisherHub.writes, publishersWritten.insert(publisherHub.noteID).inserted {
                hubNotes.append(Note(
                    id: publisherHub.noteID, markdown: LinkedMarginNote.publisher(name: publisherHub.stem, noteID: publisherHub.noteID),
                    fileName: publisherHub.stem + ".md", nameStyle: AutomaticMarginWriter.linkedStyle, clash: .skip, counts: false
                ))
            }
        }
        // Person notes: only the ones a Margin written in this pass links to, so none is written with no links to it.
        // Entries that share a note (one name tagged as a person and as an organization) write it once, from the entry
        // `Entry.precedes` puts first, so a pass never writes one note twice and every pass writes the same one (#5502).
        var personNotesWritten: Set<String> = []
        for entry in linked.sorted(by: VaultPeople.Entry.precedes) {
            guard let hub = hubs.people[VaultNoteNames.matchKey(VaultNoteNames.stem(entry.name))], hub.writes,
                  hub.noteID.hasPrefix("link:person:"), touchedPeople.contains(hub.stem),
                  personNotesWritten.insert(hub.noteID).inserted
            else { continue }
            hubNotes.append(Note(
                id: hub.noteID,
                markdown: LinkedMarginNote.person(name: hub.stem, kind: entry.kind, aliases: entry.aliases, noteID: hub.noteID),
                fileName: hub.stem + ".md", nameStyle: AutomaticMarginWriter.linkedStyle, clash: .skip, counts: false
            ))
        }
        return Composed(notes: hubNotes + contentNotes, sessionCount: sessions.count, people: foundPeople)
    }
}
