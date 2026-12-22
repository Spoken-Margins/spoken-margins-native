import Foundation
import XCTest
@testable import SessionKit

/// A payload id from outside (`spokenmargins://browser-text?payloadId=...`, `source-link?payloadId=...`) is checked
/// before any path is built from it, the way packet ids already are (#6536).
final class HandoffPayloadIDTests: XCTestCase {
    func testTheIdsHandOffWritersMakePass() {
        let uuid = UUID().uuidString
        for id in [
            uuid,
            "source-link-\(uuid)",
            "browser-text-\(uuid)",
            "browser-text-1734600000000-42", // the capture script's fallback when randomUUID is missing
            "a.b_c-1", // the Safari extension cleans ids to [A-Za-z0-9._-]
            "..abc", // dots inside a name are a name, not a parent folder
            String(repeating: "a", count: HandoffPayloadID.maxLength),
        ] {
            XCTAssertEqual(HandoffPayloadID.validated(id), id, id)
        }
        XCTAssertEqual(HandoffPayloadID.validated("  \(uuid)\n"), uuid, "surrounding whitespace is trimmed, as before")
    }

    func testIdsThatCouldNameAnotherPathAreRefused() {
        for id in [
            "", "   ", ".", "..", "...",
            "../secret", "../../Library/Preferences/x", "sub/x", "/etc/passwd", "a\\b",
            "a b", "a\u{0}b", "a%2Fb", "a:b", "a~", "é", "ａ", "\u{2024}\u{2024}", // one-dot leader lookalike
            String(repeating: "a", count: HandoffPayloadID.maxLength + 1),
        ] {
            XCTAssertNil(HandoffPayloadID.validated(id), id.debugDescription)
        }
    }
}

/// The browser-text store, which any page can reach through `spokenmargins://browser-text?payloadId=...` (#6536).
final class BrowserTextHandoffStorePayloadIDTests: XCTestCase {
    private var directory: URL!
    private var store: Gate5BrowserTextHandoffStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("handoff-id-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = Gate5BrowserTextHandoffStore(baseDirectory: directory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func handoff() -> BrowserTextHandoff {
        BrowserTextHandoff(
            captureMode: .selectedText,
            source: BrowserTextSource(url: "https://example.com/a", title: "A"),
            text: "Some text.",
            requestedContinuation: BrowserTextContinuation(startSession: true, preferredPlaybackOwner: "app")
        )
    }

    /// A payload-shaped file beside the store's folder, whose own id is the crafted string: what a read through
    /// `../` would accept before the check.
    private func writeOutsideFile() throws -> URL {
        let url = directory.appendingPathComponent("secret.json")
        let fields: [String: Any] = [
            "id": "../secret",
            "captureMode": "selected_text",
            "source": ["url": "https://example.com/a", "title": "A"],
            "text": "Some text.",
        ]
        try JSONSerialization.data(withJSONObject: fields).write(to: url)
        return url
    }

    func testAParentFolderIdReadsAndDeletesNothingOutsideTheFolder() throws {
        let outside = try writeOutsideFile()
        XCTAssertThrowsError(try store.handoff(payloadID: "../secret")) { error in
            XCTAssertEqual(error as? Gate5BrowserTextHandoffStoreError, .invalidPayload("payloadId is not a hand-off id"))
        }
        try store.deletePayload(payloadID: "../secret")
        try store.deleteFailed(payloadID: "../secret")
        XCTAssertThrowsError(try store.retryFailed(payloadID: "../secret"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path), "the file outside the folder is untouched")
    }

    func testSaveRefusesASlashOrALongId() throws {
        for id in ["sub/x", "../x", String(repeating: "a", count: HandoffPayloadID.maxLength + 1)] {
            XCTAssertThrowsError(try store.save(handoff(), payloadID: id), id)
        }
        XCTAssertEqual(try store.pendingPayloadIDs(), [])
    }

    func testAnOrdinaryIdStillRoundTrips() throws {
        let id = "browser-text-\(UUID().uuidString)"
        try store.save(handoff(), payloadID: id)
        XCTAssertEqual(try store.pendingPayloadIDs(), [id])
        XCTAssertEqual(try store.handoff(payloadID: id).source.title, "A")
        try store.quarantine(payloadID: id, reason: "test")
        XCTAssertEqual(try store.failedHandoffs().map(\.id), [id])
        try store.retryFailed(payloadID: id)
        XCTAssertEqual(try store.pendingPayloadIDs(), [id])
        try store.deletePayload(payloadID: id)
        XCTAssertEqual(try store.pendingPayloadIDs(), [])
    }

    func testAPendingFileWhoseNameTheRuleRefusesIsLeftOutOfTheDrain() throws {
        try store.save(handoff(), payloadID: "kept")
        let folder = directory.appendingPathComponent("BrowserTextHandoffs", isDirectory: true)
        try Data("{}".utf8).write(to: folder.appendingPathComponent("has space.json"))
        XCTAssertEqual(try store.pendingPayloadIDs(), ["kept"])
    }
}
