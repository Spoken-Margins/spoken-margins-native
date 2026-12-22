import XCTest
@testable import SpokenMarginsApp

/// Any web page can open `spokenmargins://source-link?payloadId=...`. The store checks the id the way the packet
/// store does before it builds a path, so `..`, a slash or a long id reads, writes and deletes nothing (#6536).
final class SourceLinkHandoffPayloadIDTests: XCTestCase {
    private var directory: URL!
    private var store: SourceLinkHandoffStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("source-link-id-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = SourceLinkHandoffStore(baseDirectory: directory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func handoff(id: String) -> SourceLinkHandoff {
        SourceLinkHandoff(id: id, inputURL: "https://example.com/a", sourceSurface: "share_sheet", startSession: false)
    }

    func testAParentFolderIdReadsAndDeletesNothingOutsideTheFolder() throws {
        let outside = directory.appendingPathComponent("secret.json")
        try JSONEncoder().encode(handoff(id: "../secret")).write(to: outside)

        XCTAssertThrowsError(try store.handoff(payloadID: "../secret")) { error in
            guard case SourceLinkHandoffStoreError.invalidPayload = error else {
                return XCTFail("expected invalidPayload, got \(error)")
            }
        }
        XCTAssertThrowsError(try SourceLinkHandoffURL.handoff(
            from: SourceLinkHandoffURL.url(forPayloadID: "../secret"), store: store
        ))
        try store.deletePayload(payloadID: "../secret")
        try store.deleteFailed(payloadID: "../secret")
        XCTAssertThrowsError(try store.retryFailed(payloadID: "../secret"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.path), "the file outside the folder is untouched")
    }

    func testSaveRefusesASlashOrALongId() {
        for id in ["sub/x", "../x", "..", String(repeating: "a", count: 201)] {
            XCTAssertThrowsError(try store.save(handoff(id: id)), id)
        }
    }

    func testTheIdsTheExtensionsWriteStillRoundTrip() throws {
        for id in ["source-link-\(UUID().uuidString)", "a.b_c-1"] {
            XCTAssertEqual(try store.save(handoff(id: id)), id)
            XCTAssertEqual(try store.handoff(payloadID: id).id, id)
            try store.quarantine(payloadID: id, reason: "test")
            try store.retryFailed(payloadID: id)
            try store.deletePayload(payloadID: id)
        }
        XCTAssertEqual(try store.pendingPayloadIDs(), [])
    }
}
