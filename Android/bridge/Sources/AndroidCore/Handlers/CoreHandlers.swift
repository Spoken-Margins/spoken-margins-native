import Foundation
#if canImport(Android)
import Android
#endif
import SessionKitPersistence

/// Opening the Library.
enum CoreHandlers {
    struct Open: Decodable { let filesDir: String; let cacheDir: String; let caBundle: String? }
    struct Opened: Encodable { let schemaVersion: Int }

    static let table: [String: CoreHandler] = [
        "core.open": method { (input: Open) in
            // Foundation's URLSession is libcurl here, and Android keeps its root certificates where libcurl doesn't look.
            // Kotlin writes them to one PEM file.
            if let bundle = input.caBundle { setenv("URLSessionCertificateAuthorityInfoFile", bundle, 1) }
            #if canImport(Android)
            // Android sets no TMPDIR for apps, and Foundation's fallback there is a folder apps can't write.
            setenv("TMPDIR", input.cacheDir, 1)
            #endif
            try CoreContext.open(files: URL(fileURLWithPath: input.filesDir), cache: URL(fileURLWithPath: input.cacheDir))
            return Opened(schemaVersion: SQLiteSessionStore.currentSchemaVersion)
        },
    ]
}
