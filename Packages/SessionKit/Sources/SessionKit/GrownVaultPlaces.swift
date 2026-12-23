import Foundation

/// Which vault each grown folder writes into (#6062), and where a project's notes sit in it (#5552): what decides
/// whether a tag may be written there, and whether a filed Margin is already in the same vault.
public struct GrownVaultPlace: Equatable, Sendable {
    /// The vault's key for tags: its root when known, else the folder picked. Nil for a folder outside any vault.
    public var key: String?
    /// The vault's root, only when it is really known.
    public var root: String?
    /// The vault's name and where the notes folder sits in it, when the root can't be seen.
    public var vaultName: String?
    public var pathInVault: String?

    public init(key: String? = nil, root: String? = nil, vaultName: String? = nil, pathInVault: String? = nil) {
        self.key = key
        self.root = root
        self.vaultName = vaultName
        self.pathInVault = pathInVault
    }

    public struct Folder: Sendable {
        public var destination: GrownNotesDestination
        /// The folder the listener picked, with its access open, and the folder the notes go in.
        public var access: URL
        public var notesFolder: URL

        public init(destination: GrownNotesDestination, access: URL, notesFolder: URL) {
            self.destination = destination
            self.access = access
            self.notesFolder = notesFolder
        }
    }

    /// By destination id. `vocabularyKeys` are the vaults read before, one of which the listener may have chosen for a
    /// folder that can't see its own vault's top.
    public static func places(_ folders: [Folder], vocabularyKeys: Set<String>) -> [String: GrownVaultPlace] {
        func containing(_ path: String, in roots: Set<String>) -> String? {
            roots.filter { path == $0 || path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
        }
        var places: [String: GrownVaultPlace] = [:]
        var roots = vocabularyKeys
        for folder in folders where !folder.destination.filedOnly {
            let destination = folder.destination
            let notes = VaultVocabulary.key(for: folder.notesFolder)
            var root = NotesPlace.vaultRoot(of: folder.notesFolder).map(VaultVocabulary.key(for:))
                ?? containing(notes, in: vocabularyKeys)
            if root == nil, destination.linksNotes, let path = destination.pathInVault, !path.isEmpty, notes.hasSuffix("/" + path) {
                root = String(notes.dropLast(path.count + 1))
            }
            if let root { roots.insert(root) }
            places[destination.id] = GrownVaultPlace(
                key: root ?? (destination.linksNotes ? VaultVocabulary.key(for: folder.access) : nil), root: root,
                vaultName: destination.vaultName, pathInVault: destination.pathInVault
            )
        }
        for folder in folders where folder.destination.filedOnly {
            let destination = folder.destination
            let notes = VaultVocabulary.key(for: folder.notesFolder)
            let root = containing(notes, in: roots) ?? NotesPlace.vaultRoot(of: folder.notesFolder).map(VaultVocabulary.key(for:))
            places[destination.id] = GrownVaultPlace(
                key: root, root: root, vaultName: destination.vaultName, pathInVault: destination.pathInVault
            )
        }
        return places
    }

    /// The path inside `other`'s vault of a file this folder writes, without `.md`, when both are in the same vault;
    /// nil when they aren't, or it can't be told.
    public func linkPath(to fileName: String, notesFolder: URL, from other: GrownVaultPlace) -> String? {
        let stem = fileName.hasSuffix(".md") ? String(fileName.dropLast(3)) : fileName
        if let root, let otherRoot = other.root {
            guard root == otherRoot else { return nil }
            let notes = VaultVocabulary.key(for: notesFolder)
            guard notes == root || notes.hasPrefix(root + "/") else { return nil }
            let inside = notes == root ? "" : String(notes.dropFirst(root.count + 1)) + "/"
            return inside + stem
        }
        guard let vaultName, vaultName == other.vaultName, let pathInVault, other.pathInVault != nil else { return nil }
        return (pathInVault.isEmpty ? "" : pathInVault + "/") + stem
    }

    /// The "Filed in" links for an every-Margin folder, by session-scoped Margin id: only for a Margin that the project's
    /// note in the same vault already holds, so its words are never taken out of one note before they are in another.
    public static func filedElsewhere(
        for place: GrownVaultPlace, filings: MarginFilingBook,
        projects: [(id: String, name: String, place: GrownVaultPlace, notesFolder: URL, held: [GrownNotesWriter.Held])]
    ) -> [String: [GrownFiledLink]] {
        var links: [String: [GrownFiledLink]] = [:]
        for project in projects {
            for held in project.held {
                for filing in filings.filings.values.sorted(by: { $0.marginID < $1.marginID })
                where filing.filedProjectID == project.id && filing.itemID == held.itemID
                    && filing.marginID == Interjection.sessionScopedId(sessionId: filing.sessionID, id: held.marginID) {
                    // A path a `[[…]]` can't hold gives no link, so the words stay in this note too.
                    guard let path = project.place.linkPath(to: held.fileName, notesFolder: project.notesFolder, from: place),
                          path.rangeOfCharacter(from: CharacterSet(charactersIn: "[]#^|")) == nil
                    else { continue }
                    links[filing.marginID, default: []].append(
                        GrownFiledLink(label: project.name, path: path, holdsWords: held.holdsWords))
                }
            }
        }
        return links
    }
}
