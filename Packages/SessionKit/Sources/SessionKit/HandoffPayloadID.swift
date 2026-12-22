import Foundation

/// The check every App Group hand-off store makes on a payload id before it builds a file path from it (#6536).
///
/// A payload id reaches the app from outside: any web page can open `spokenmargins://source-link?payloadId=...` or
/// `spokenmargins://browser-text?payloadId=...`. The stores append the id to a folder as a path component, so an id
/// holding `/` or `..` would name a file outside that folder. The packet store already allows only `[a-zA-Z0-9-]`
/// (`SpokenMarginsPackageHandoff.swift`); these stores allow the wider set their writers already use: UUIDs and
/// `source-link-<uuid>` ids from the extensions, and the Safari extension's ids, which it cleans to `[A-Za-z0-9._-]`
/// (`SafariWebExtensionHandler.sanitizedPayloadID`). An id made only of dots is refused, and so is one longer than
/// `maxLength`, which leaves room for the `.json` extension under the file system's 255-byte name limit.
///
/// Foundation only: the share, Safari and widget extensions compile this file by path (`project.yml`), since they
/// don't link SessionKit.
public enum HandoffPayloadID {
    public static let maxLength = 200

    /// The id with surrounding whitespace trimmed, or nil when it is empty or could name a path outside its folder.
    public static func validated(_ raw: String) -> String? {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.utf8.count <= maxLength else { return nil }
        guard id.unicodeScalars.allSatisfy(isAllowed) else { return nil }
        guard !id.allSatisfy({ $0 == "." }) else { return nil }
        return id
    }

    private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9", "-", "_", ".": return true
        default: return false
        }
    }
}
