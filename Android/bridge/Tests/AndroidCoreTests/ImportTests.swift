import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import Testing

@testable import AndroidCore

@Suite
struct ImportTests {
    @Test func aCopyThatFailsPartWayLeavesNothing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        let context = CoreContext(store: store, files: root, cache: root.appendingPathComponent("cache"))
        struct DiskFull: Error {}
        #expect(throws: DiskFull.self) {
            _ = try ImportHandlers.ownedCopy(root, root: "Audiobooks", name: "a.mp3", context: context) { _, destination in
                try Data("half".utf8).write(to: destination)
                throw DiskFull()
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Audiobooks").path) == [])
    }

    @Test func aPacketSharedWithoutAnExtensionIsStillAPacket() {
        #expect(ImportHandlers.fileExtension(forMimeType: InterjectionPackageArchive.mimeType) == "spokenmargins")
    }

    @Test func aBrowserCheckPageIsRefused() throws {
        let outcome = try ImportHandlers.page(ImportHandlers.Page(
            requestedURL: "https://www.jstor.org/stable/1914185", url: "https://www.jstor.org/stable/1914185",
            title: "Client Challenge", text: "A required part of this site couldn\u{2019}t load."))
        #expect(outcome.status == "failed")
        #expect(outcome.message == BrowserCheckPage.reason)
    }
}
