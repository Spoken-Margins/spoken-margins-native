import Foundation

/// Where a picked folder's grown notes go, and whether they link (#6004, rules 1 and 2).
public struct NotesPlace: Equatable, Sendable {
    public static let folderName = "Spoken Margins"

    /// Relative to the picked folder; nil writes in it directly.
    public var notesSubfolder: String?
    public var linksNotes: Bool
    public var vaultName: String?
    /// Where the notes folder sits inside the vault ("" for its top); nil when not known.
    public var pathInVault: String?

    public init(notesSubfolder: String?, linksNotes: Bool, vaultName: String?, pathInVault: String?) {
        self.notesSubfolder = notesSubfolder
        self.linksNotes = linksNotes
        self.vaultName = vaultName
        self.pathInVault = pathInVault
    }

    /// The row the listener tapped on "Where are your notes?".
    public enum Route: Sendable {
        case obsidian
        case anotherFolder
    }

    public enum Resolution: Equatable, Sendable {
        case place(NotesPlace)
        /// The picked folder holds two or more vaults: ask which, then resolve again with `chosenVault`.
        case chooseVault([String])
    }

    /// Rule 1. A picked folder holding `.obsidian` is a vault: write in "Spoken Margins" inside it. A folder whose direct
    /// children include one vault: that vault; two or more: ask. After the Obsidian row, any other folder is one inside a
    /// vault: write in it directly, naming the vault from the path. After Another folder: "Spoken Margins" inside it, or the
    /// folder itself when it is empty or already has that name. Rule 2: links on for a vault and the Obsidian row.
    public static func resolve(picked: URL, route: Route, chosenVault: String? = nil, fileManager: FileManager = .default) -> Resolution {
        if isVault(picked, fileManager: fileManager) {
            return .place(NotesPlace(
                notesSubfolder: folderName, linksNotes: true, vaultName: picked.lastPathComponent, pathInVault: folderName
            ))
        }
        let vaults = childVaults(of: picked, fileManager: fileManager)
        if let chosenVault, vaults.contains(chosenVault) {
            return .place(insideChildVault(chosenVault))
        }
        if vaults.count == 1 { return .place(insideChildVault(vaults[0])) }
        if vaults.count > 1 { return .chooseVault(vaults) }
        switch route {
        case .obsidian:
            let located = vaultLocation(of: picked, fileManager: fileManager)
            return .place(NotesPlace(notesSubfolder: nil, linksNotes: true, vaultName: located?.vault, pathInVault: located?.path))
        case .anotherFolder:
            let direct = picked.lastPathComponent == folderName || visibleChildren(of: picked, fileManager: fileManager).isEmpty
            return .place(NotesPlace(notesSubfolder: direct ? nil : folderName, linksNotes: false, vaultName: nil, pathInVault: nil))
        }
    }

    static func insideChildVault(_ vault: String) -> NotesPlace {
        NotesPlace(notesSubfolder: vault + "/" + folderName, linksNotes: true, vaultName: vault, pathInVault: folderName)
    }

    public static func isVault(_ folder: URL, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        return fileManager.fileExists(atPath: folder.appendingPathComponent(".obsidian").path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    static func visibleChildren(of folder: URL, fileManager: FileManager) -> [String] {
        ((try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
    }

    /// The names of the vaults directly inside `folder`, sorted.
    static func childVaults(of folder: URL, fileManager: FileManager) -> [String] {
        visibleChildren(of: folder, fileManager: fileManager)
            .filter { isVault(folder.appendingPathComponent($0, isDirectory: true), fileManager: fileManager) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The top of the vault `folder` is in, when it can be seen: an ancestor holding `.obsidian`, or the vault folder in
    /// Obsidian's iCloud container. Nil otherwise.
    public static func vaultRoot(of folder: URL, fileManager: FileManager = .default) -> URL? {
        let parts = folder.standardizedFileURL.pathComponents
        var ancestor = folder.standardizedFileURL
        var depth = 0
        while ancestor.pathComponents.count > 1, depth < 40 {
            if isVault(ancestor, fileManager: fileManager) { return ancestor }
            ancestor = ancestor.deletingLastPathComponent()
            depth += 1
        }
        for (index, part) in parts.enumerated() where part == "iCloud~md~obsidian" {
            guard parts.count > index + 2, parts[index + 1] == "Documents" else { continue }
            return parts[1...(index + 2)].reduce(URL(fileURLWithPath: "/")) { $0.appendingPathComponent($1, isDirectory: true) }
        }
        return nil
    }

    /// For a folder inside a vault: the vault's name and the path from it, from an ancestor holding `.obsidian` when it
    /// can be seen, else from the part of the path after Obsidian's Documents folder (iCloud's `iCloud~md~obsidian/
    /// Documents/<vault>/…`). Nil when neither shows it: Open in Obsidian then opens
    /// Obsidian without a note.
    static func vaultLocation(of folder: URL, fileManager: FileManager) -> (vault: String, path: String)? {
        let parts = folder.standardizedFileURL.pathComponents
        var ancestor = folder.standardizedFileURL
        var depth = 0
        while ancestor.pathComponents.count > 1, depth < 40 {
            if isVault(ancestor, fileManager: fileManager) {
                let rest = parts.dropFirst(ancestor.pathComponents.count)
                return (ancestor.lastPathComponent, rest.joined(separator: "/"))
            }
            ancestor = ancestor.deletingLastPathComponent()
            depth += 1
        }
        return vaultFromPath(parts)
    }

    /// Obsidian's iCloud folder is `iCloud~md~obsidian/Documents/<vault>/…`. Only that exact container name counts: a
    /// folder the listener named "My Obsidian Notes" says nothing. An on-phone vault's path (`…/Application/<id>/
    /// Documents/<vault>`) shows no vault, so it gives nil and Open in Obsidian opens Obsidian without a note.
    static func vaultFromPath(_ parts: [String]) -> (vault: String, path: String)? {
        for (index, part) in parts.enumerated() where part == "iCloud~md~obsidian" {
            let start = index + 2
            guard parts.indices.contains(index + 1), parts[index + 1] == "Documents", parts.indices.contains(start) else { continue }
            return (parts[start], parts.dropFirst(start + 1).joined(separator: "/"))
        }
        return nil
    }
}
