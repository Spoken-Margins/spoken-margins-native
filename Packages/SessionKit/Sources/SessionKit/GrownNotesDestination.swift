import Foundation

/// A notes folder set up through "Grow your notes" (#6004).
///
/// These live in their own file, `GrownNotesDestinations.json`, never in `MarginOutputDestinations.json`: an older build
/// reading that file would take one of these for an old-style folder and write old-style notes into the vault.
public struct GrownNotesDestination: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    /// What the listener calls it: the picked folder's name ("My Vault").
    public var name: String
    /// A security-scoped bookmark for the folder the listener picked. Opaque here; the app creates and resolves it.
    public var bookmark: Data
    /// The folder the notes go in, relative to the picked one ("Spoken Margins", "My Vault/Spoken Margins"); nil writes
    /// into the picked folder itself.
    public var notesSubfolder: String?
    /// Links on: wikilinks, block ids and the source note. On for a vault and for the Obsidian row.
    public var linksNotes: Bool
    /// The Obsidian vault's name, when known, for "Open in Obsidian".
    public var vaultName: String?
    /// Where the notes folder sits inside the vault ("Spoken Margins", or "" for the vault's top). Nil when not known.
    public var pathInVault: String?
    public var shape: GrownNotesShape
    /// False until the listener picks a shape: a folder switched over from before shows the two pictures, neither ticked.
    public var shapeChosen: Bool
    /// Only Margins recorded from then on; nil means all. Set when connected from Settings without "Send my earlier
    /// Margins too".
    public var marginsSince: Date?
    public var includesContext: Bool
    public var isEnabled: Bool
    /// True from the pick until the first note is written or delivery starts. A folder still marked so at launch was
    /// made by a pick the app ended during, and is removed (only a pick-made folder ever carries it).
    public var awaitingFirstNote = false
    /// An older per-source folder switched over (#5551): the ids of the Margins it owed at the switch, with no note in it
    /// yet (see `OlderFolderSwitch.earlierMargins`). They are written whatever `marginsSince` says. Nil for every other
    /// folder.
    public var earlierMargins: [String]?

    public init(
        id: String = UUID().uuidString, name: String, bookmark: Data, notesSubfolder: String?, linksNotes: Bool,
        vaultName: String? = nil, pathInVault: String? = nil, shape: GrownNotesShape = .item, shapeChosen: Bool = true,
        marginsSince: Date? = nil, includesContext: Bool = true, isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.bookmark = bookmark
        self.notesSubfolder = notesSubfolder
        self.linksNotes = linksNotes
        self.vaultName = vaultName
        self.pathInVault = pathInVault
        self.shape = shape
        self.shapeChosen = shapeChosen
        self.marginsSince = marginsSince
        self.includesContext = includesContext
        self.isEnabled = isEnabled
    }

    public init(place: NotesPlace, name: String, bookmark: Data, marginsSince: Date? = nil) {
        self.init(
            name: name, bookmark: bookmark, notesSubfolder: place.notesSubfolder, linksNotes: place.linksNotes,
            vaultName: place.vaultName, pathInVault: place.pathInVault, marginsSince: marginsSince
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, bookmark, notesSubfolder, linksNotes, vaultName, pathInVault, shape, shapeChosen, marginsSince, includesContext, isEnabled
        case awaitingFirstNote, earlierMargins
    }

    /// As `MarginOutputDestination`: a missing field takes its default; one present but unreadable (a newer build's
    /// value) loads the folder paused, so it never delivers more than the listener allowed.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        bookmark = try container.decode(Data.self, forKey: .bookmark)
        var unreadable = false
        func value<T: Decodable>(_ key: CodingKeys, default fallback: T) -> T {
            do { return try container.decodeIfPresent(T.self, forKey: key) ?? fallback }
            catch { unreadable = true; return fallback }
        }
        notesSubfolder = value(.notesSubfolder, default: String?.none)
        linksNotes = value(.linksNotes, default: false)
        vaultName = value(.vaultName, default: String?.none)
        pathInVault = value(.pathInVault, default: String?.none)
        shape = value(.shape, default: GrownNotesShape.item)
        shapeChosen = value(.shapeChosen, default: true)
        marginsSince = value(.marginsSince, default: Date?.none)
        includesContext = value(.includesContext, default: true)
        isEnabled = value(.isEnabled, default: true)
        awaitingFirstNote = value(.awaitingFirstNote, default: false)
        earlierMargins = value(.earlierMargins, default: [String]?.none)
        if unreadable { isEnabled = false }
    }

    /// The folder the notes are written in, under the resolved picked folder.
    public func notesFolder(in picked: URL) -> URL {
        guard let sub = notesSubfolder, !sub.isEmpty else { return picked }
        return sub.split(separator: "/").reduce(picked) { $0.appendingPathComponent(String($1), isDirectory: true) }
    }

    /// The Obsidian link for a file in the notes folder, the vault alone when the path inside it isn't known, or Obsidian
    /// alone when the vault isn't known ("If the path doesn't show it, Open in Obsidian just opens Obsidian").
    public func obsidianURL(fileName: String?) -> URL? {
        guard let vaultName else { return URL(string: "obsidian://open") }
        guard let fileName, let pathInVault else { return GrownNote.obsidianURL(vault: vaultName, pathInVault: nil) }
        return GrownNote.obsidianURL(vault: vaultName, pathInVault: pathInVault.isEmpty ? fileName : pathInVault + "/" + fileName)
    }
}

/// The grown-notes folders as one JSON file beside `MarginOutputDestinations.json`.
public struct GrownNotesDestinationStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) { self.fileURL = fileURL }

    public static func defaultFileURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("SpokenMargins/GrownNotesDestinations.json")
    }

    private struct FileContents: Codable {
        var version = 1
        var destinations: [GrownNotesDestination]

        init(destinations: [GrownNotesDestination]) { self.destinations = destinations }
        private enum CodingKeys: String, CodingKey { case version, destinations }
        private struct Skipped: Decodable {}

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = (try? container.decodeIfPresent(Int.self, forKey: .version)) ?? 1
            var elements = try container.nestedUnkeyedContainer(forKey: .destinations)
            var readable: [GrownNotesDestination] = []
            while !elements.isAtEnd {
                if let destination = try? elements.decode(GrownNotesDestination.self) { readable.append(destination) }
                else { _ = try? elements.decode(Skipped.self) }
            }
            destinations = readable
        }
    }

    /// The saved folders; empty when none was ever saved. A file that exists but can't be read throws.
    public func load() throws -> [GrownNotesDestination] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        return try JSONDecoder().decode(FileContents.self, from: Data(contentsOf: fileURL)).destinations
    }

    public func save(_ destinations: [GrownNotesDestination]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(FileContents(destinations: destinations)).write(to: fileURL, options: .atomic)
    }

    /// Switches an older folder over (rule 10's "an older folder switched over"): it is saved here first, then taken out
    /// of the old store, so a switch stopped halfway leaves it in both, and `merged` lets this file win.
    public func switchOver(
        _ old: MarginOutputDestination, oldStore: MarginOutputDestinationStore, place: NotesPlace, earlierMargins: [String]? = nil
    ) throws -> GrownNotesDestination {
        var current = try load()
        var switched = GrownNotesDestination(
            id: old.id, name: old.name, bookmark: old.bookmark, notesSubfolder: place.notesSubfolder,
            linksNotes: place.linksNotes || old.linksNotes, vaultName: place.vaultName, pathInVault: place.pathInVault,
            shape: .item, shapeChosen: false, marginsSince: Date(), includesContext: old.includesContext, isEnabled: old.isEnabled
        )
        switched.earlierMargins = earlierMargins.flatMap { $0.isEmpty ? nil : $0 }
        if let existing = current.first(where: { $0.id == old.id }) { switched = existing } else { current.append(switched) }
        try save(current)
        let remaining = (try oldStore.load() ?? []).filter { $0.id != old.id }
        try oldStore.save(remaining)
        return switched
    }

    /// The old folders with any that were switched over left out: when both files hold one, this file wins.
    public static func merged(old: [MarginOutputDestination], grown: [GrownNotesDestination]) -> [MarginOutputDestination] {
        let grownIDs = Set(grown.map(\.id))
        return old.filter { !grownIDs.contains($0.id) }
    }
}

extension GrownNotesDestination {
    /// Choose It Again (#5551): the listener picked the notes folder itself where it is now (renamed or moved in Files).
    /// The notes go straight into it, and the place inside a vault follows it, so Open in Obsidian finds the note. Links
    /// stay as they were. With links on, a pick that would need "which vault?" keeps a place with no vault.
    public func chosenAgain(picked: URL, fileManager: FileManager = .default) -> GrownNotesDestination {
        var moved = self
        moved.notesSubfolder = nil
        moved.vaultName = nil
        moved.pathInVault = nil
        if linksNotes, case .place(let place) = NotesPlace.resolve(picked: picked, route: .obsidian, fileManager: fileManager),
           place.notesSubfolder == nil {
            moved.vaultName = place.vaultName
            moved.pathInVault = place.pathInVault
        }
        return moved
    }

    /// "Link notes for Obsidian" turned on for a grown folder (#6356): the vault its notes folder sits in, so Open in
    /// Obsidian can find a note. `chosenAgain`'s rule on the notes folder itself: a place with no new subfolder only (a
    /// folder holding two vaults, or a plain folder that would get a "Spoken Margins" inside it, gives nil), plus the
    /// notes folder being a vault itself (path ""). Nil leaves "Open in Obsidian" as it was; the caller only ever takes
    /// `vaultName` and `pathInVault` from this, never the subfolder.
    public static func vault(ofNotesFolder notesFolder: URL, fileManager: FileManager = .default) -> (vaultName: String, pathInVault: String?)? {
        if NotesPlace.isVault(notesFolder, fileManager: fileManager) { return (notesFolder.lastPathComponent, "") }
        guard case .place(let place) = NotesPlace.resolve(picked: notesFolder, route: .obsidian, fileManager: fileManager),
              place.notesSubfolder == nil, let vaultName = place.vaultName
        else { return nil }
        return (vaultName, place.pathInVault)
    }

    /// The switch flipped (#6356): only `linksNotes` changes, and, turning on with no vault known yet, the vault found
    /// for the notes folder. Where the notes are written (`notesSubfolder`, `bookmark`) never moves. Turning off keeps
    /// the vault, for a later on.
    public func linking(_ on: Bool, vault: (vaultName: String, pathInVault: String?)? = nil) -> GrownNotesDestination {
        var changed = self
        changed.linksNotes = on
        if on, changed.vaultName == nil, let vault {
            changed.vaultName = vault.vaultName
            changed.pathInVault = vault.pathInVault
        }
        return changed
    }

    /// What a folder picked by Change Folder, Reselect Folder or Choose It Again is to this one (#5551). The notes folder
    /// inside the pick is asked first, so a vault root holding a file of the listener's named like one of the notes never
    /// takes the notes out of their folder. The pick counts as the notes folder itself only while that folder is missing
    /// and the notes go in a folder inside the pick. `holdsFiles` asks whether a folder holds any file this record names;
    /// `holdsOwnFiles` whether one of those files is still the app's own note, so a vault root holding only a listener's
    /// note by the same name is never taken for the missing notes folder.
    public func pick(
        _ picked: URL, notesFolderMissing: Bool, holdsFiles: @Sendable (URL) async throws -> Bool,
        holdsOwnFiles: @Sendable (URL) async throws -> Bool
    ) async throws -> GrownFolderPick {
        if try await holdsFiles(notesFolder(in: picked)) { return .carriesOn }
        if notesSubfolder != nil, notesFolderMissing, try await holdsOwnFiles(picked) { return .chosenAgain }
        return .startsAfresh
    }

    /// The notes folder's own name, for the page and the missing-folder line: the last part of `notesSubfolder`, or the
    /// picked folder's name when the notes go straight into it.
    public func notesFolderName(pickedName: String) -> String {
        OlderFolderCardWords.notesFolderName(notesSubfolder: notesSubfolder, pickedName: pickedName)
    }
}

/// See `GrownNotesDestination.pick(_:notesFolderMissing:holdsFiles:holdsOwnFiles:)`.
public enum GrownFolderPick: Equatable, Sendable {
    /// The notes folder inside the pick holds this folder's notes: everything carries on.
    case carriesOn
    /// The pick is the missing notes folder itself, renamed or moved in Files: the notes go straight into it.
    case chosenAgain
    /// Neither: the record is forgotten and notes start afresh in the pick.
    case startsAfresh
}

/// What a Spoken Note does with a grown notes folder (#5551).
public enum GrownSpokenNoteTarget: Equatable, Sendable {
    case write
    /// The folder never had a note: it is made, as the grown writer makes it.
    case create
    /// The notes folder went missing after notes were written: a Spoken Note never makes it again; the page already asks.
    case skip

    public static func action(notesFolderExists: Bool, hasWritten: Bool) -> GrownSpokenNoteTarget {
        if notesFolderExists { return .write }
        return hasWritten ? .skip : .create
    }
}
