import Foundation
import XCTest
@testable import SessionKit

/// A Watch recording the Watch said "didn't save" is never adopted and sent to the phone later (#6550), while a
/// crash's leftover recording still is.
final class WatchRecordingFolderTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "watch-recordings-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func recording(_ id: String) throws -> URL {
        let url = folder.appending(path: "\(id).\(WatchRecordingFolder.recordingExtension)")
        try Data("aac bytes \(id)".utf8).write(to: url)
        return url
    }

    func testRecordingReportedNotSavedIsNeverAdopted() throws {
        let unsaved = try recording("unsaved")
        XCTAssertNil(WatchRecordingFolder.keepIfSaved(unsaved, sha256: nil))
        XCTAssertFalse(FileManager.default.fileExists(atPath: unsaved.path))
        XCTAssertEqual(WatchRecordingFolder.orphanCandidates(in: folder, excluding: []), [])
    }

    func testSavedRecordingStaysOnDisk() throws {
        let saved = try recording("saved")
        XCTAssertEqual(WatchRecordingFolder.keepIfSaved(saved, sha256: "abc"), "abc")
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path))
        // Held by the ledger once recorded, so not an orphan.
        XCTAssertEqual(WatchRecordingFolder.orphanCandidates(in: folder, excluding: [saved.lastPathComponent]), [])
    }

    func testCrashLeftoverIsStillAdoptedBesideAnUnsavedOne() throws {
        let crashed = try recording("crashed") // never reached Stop
        let unsaved = try recording("unsaved")
        WatchRecordingFolder.keepIfSaved(unsaved, sha256: nil)
        let held = try recording("held")
        try Data().write(to: folder.appending(path: "WatchLinkState.json"))
        let candidates = WatchRecordingFolder.orphanCandidates(in: folder, excluding: [held.lastPathComponent])
        XCTAssertEqual(candidates.map(\.lastPathComponent), [crashed.lastPathComponent])
    }

    func testMissingFolderHasNoCandidates() {
        let missing = folder.appending(path: "nope", directoryHint: .isDirectory)
        XCTAssertEqual(WatchRecordingFolder.orphanCandidates(in: missing, excluding: []), [])
    }
}
