import Foundation
import XCTest
import SessionKitTestInputs
@testable import SessionKit

/// The Watch app has no test target (#6526). The two decisions `WatchLink` made inline between its ledger and its
/// recordings folder, which Margins to hand to WatchConnectivity and which leftover files to adopt at launch, now live
/// in `WatchRecordingFolder` and are tested here on real files. The last test checks the Watch app still calls them,
/// so these tests keep covering the code the Watch runs and not a copy of it.
final class WatchLinkGlueTests: XCTestCase {
    private var folder: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "watch-glue-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func file(_ id: String) throws -> URL {
        let url = folder.appending(path: "\(id).\(WatchRecordingFolder.recordingExtension)")
        try Data("aac bytes \(id)".utf8).write(to: url)
        return url
    }

    private func held(_ ids: [String]) -> WatchMarginLedger {
        var ledger = WatchMarginLedger()
        for (index, id) in ids.enumerated() {
            let transfer = WatchMarginTransfer(id: id, wallStart: now.addingTimeInterval(Double(index)), durationMs: 1_000, sha256: "sha-\(id)")
            ledger.record(transfer, fileName: "\(id).\(WatchRecordingFolder.recordingExtension)", now: now)
        }
        return ledger
    }

    // MARK: Which due Margins are sent

    func testOnlyMarginsWithTheirRecordingOnDiskAreSentInLedgerOrder() throws {
        let ledger = held(["a", "gone", "b"])
        let a = try file("a")
        let b = try file("b") // "gone" has no file: the app ended between removing it and saving the ledger (#6521)
        let due = ledger.due(now: now, inFlight: [])
        XCTAssertEqual(due, ["a", "gone", "b"])

        let sendable = WatchRecordingFolder.sendable(due, in: ledger, directory: folder)
        XCTAssertEqual(sendable.map(\.id), ["a", "b"])
        XCTAssertEqual(sendable.map { $0.url.standardizedFileURL }, [a.standardizedFileURL, b.standardizedFileURL])
    }

    func testAMarginWhoseFileIsMissingStaysHeldAndIsNotMarkedSent() throws {
        var ledger = held(["gone"])
        let sendable = WatchRecordingFolder.sendable(ledger.due(now: now, inFlight: []), in: ledger, directory: folder)
        XCTAssertTrue(sendable.isEmpty)
        // WatchLink marks only what `sendable` returns, so the Margin keeps its "saved" row and its place in the ledger.
        for (id, _) in sendable { _ = ledger.markSent(id, now: now) }
        XCTAssertEqual(ledger.held("gone")?.status, .saved)
        XCTAssertEqual(ledger.holdingIds, ["gone"])
    }

    func testAnIdTheLedgerNoLongerHoldsIsNotSentEvenWithItsFile() throws {
        var ledger = held(["a"])
        try file("a")
        _ = ledger.delete("a")
        XCTAssertTrue(WatchRecordingFolder.sendable(["a"], in: ledger, directory: folder).isEmpty)
    }

    func testAFolderThatIsGoneSendsNothing() {
        let ledger = held(["a"])
        let missing = folder.appending(path: "nope", directoryHint: .isDirectory)
        XCTAssertTrue(WatchRecordingFolder.sendable(["a"], in: ledger, directory: missing).isEmpty)
    }

    // MARK: Adopting leftover recordings at launch

    private func orphan(_ id: String, createdAt: Date, duration: TimeInterval = 2.5) throws -> WatchRecordingFolder.Orphan {
        WatchRecordingFolder.Orphan(url: try file(id), createdAt: createdAt, duration: duration, sha256: "sha-\(id)")
    }

    func testAnOrphanBecomesASavedMarginNamedByItsFile() throws {
        var ledger = WatchMarginLedger()
        let made = now.addingTimeInterval(-60)
        let added = WatchRecordingFolder.adopt([try orphan("crash-1", createdAt: made)], into: &ledger, now: now)

        XCTAssertEqual(added, ["crash-1"])
        let item = try XCTUnwrap(ledger.held("crash-1"))
        XCTAssertEqual(item.fileName, "crash-1.m4a")
        XCTAssertEqual(item.status, .saved)
        XCTAssertEqual(item.savedAt, now)
        XCTAssertEqual(item.transfer.wallStart, made)
        XCTAssertEqual(item.transfer.durationMs, 2_500)
        XCTAssertEqual(item.transfer.sha256, "sha-crash-1")
        // No session and no item: the phone files it by time, as it always has for an adopted recording.
        XCTAssertNil(item.transfer.sessionId)
        XCTAssertNil(item.transfer.itemTarget)
        // Adopted Margins are sent like any other.
        XCTAssertEqual(ledger.due(now: now, inFlight: []), ["crash-1"])
        XCTAssertEqual(WatchRecordingFolder.sendable(ledger.due(now: now, inFlight: []), in: ledger, directory: folder).map(\.id), ["crash-1"])
    }

    func testAnOrphanWhoseIdIsAlreadyHeldIsNotAddedTwice() throws {
        var ledger = held(["a"])
        let before = ledger
        let added = WatchRecordingFolder.adopt([try orphan("a", createdAt: now)], into: &ledger, now: now)
        XCTAssertEqual(added, [])
        XCTAssertEqual(ledger, before)
    }

    func testAnOrphanTheListenerDeletedIsNotAdoptedAgain() throws {
        var ledger = held(["deleted"])
        _ = ledger.delete("deleted")
        let added = WatchRecordingFolder.adopt([try orphan("deleted", createdAt: now)], into: &ledger, now: now)
        XCTAssertEqual(added, [])
        XCTAssertNil(ledger.held("deleted"))
    }

    /// #6521: the Watch saves the ledger before removing a recording, so an app ended between the two leaves the file of a
    /// Margin already filed or deleted. The launch removes it (`spare`) rather than adopt it, and keeps an unknown one.
    func testAFiledOrDeletedMarginsLeftoverIsSpareAndNotAdopted() throws {
        var ledger = held(["filed", "deleted"])
        let filedAnswer = WatchMarginAnswer(
            receipt: WatchMarginReceipt(captureId: "filed", sha256: "sha-filed", status: .stored), outcome: .filed
        )
        XCTAssertEqual(ledger.apply(filedAnswer, now: now), .filed(fileName: "filed.m4a"))
        _ = ledger.delete("deleted")
        let orphans = [
            try orphan("filed", createdAt: now), try orphan("deleted", createdAt: now), try orphan("unknown", createdAt: now)
        ]

        XCTAssertEqual(WatchRecordingFolder.spare(orphans, in: ledger), ["filed.m4a", "deleted.m4a"])
        XCTAssertEqual(WatchRecordingFolder.adopt(orphans, into: &ledger, now: now), ["unknown"])
        XCTAssertEqual(ledger.holdingIds, ["unknown"])
    }

    func testSeveralOrphansAreAdoptedFromTheFolderScan() throws {
        var ledger = held(["kept"])
        try file("kept")
        let first = try file("b-orphan")
        let second = try file("a-orphan")
        let candidates = WatchRecordingFolder.orphanCandidates(in: folder, excluding: Set(ledger.held.map(\.fileName)))
        XCTAssertEqual(candidates.map(\.lastPathComponent), [second.lastPathComponent, first.lastPathComponent])
        let orphans = candidates.map { WatchRecordingFolder.Orphan(url: $0, createdAt: now, duration: 1, sha256: "x") }
        XCTAssertEqual(WatchRecordingFolder.adopt(orphans, into: &ledger, now: now), ["a-orphan", "b-orphan"])
        XCTAssertEqual(ledger.holdingIds, ["kept", "a-orphan", "b-orphan"])
    }

    // MARK: The Watch app runs this code

    /// Fails if `WatchLink` goes back to deciding these inline, where no test reaches them.
    func testTheWatchAppCallsTheTestedCode() throws {
        let root = try TestInputs.directory(.appWatchApp).standardizedFileURL
        let source = try String(contentsOf: root.appending(path: "Sources/WatchLink.swift"), encoding: .utf8)
        let code = source.split(separator: "\n").map { $0.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first ?? "" }
            .joined(separator: "\n")
        XCTAssertTrue(code.contains("WatchRecordingFolder.sendable("), "WatchLink.sendDue must pick what to send with WatchRecordingFolder.sendable")
        XCTAssertTrue(code.contains("WatchRecordingFolder.adopt("), "WatchLink.adoptOrphans must adopt with WatchRecordingFolder.adopt")
        XCTAssertTrue(code.contains("WatchRecordingFolder.spare("), "WatchLink.adoptOrphans must find leftover files with WatchRecordingFolder.spare")
        XCTAssertFalse(code.contains("fileExists("), "WatchLink checks a recording's file inline again; use WatchRecordingFolder.sendable")
        // Only a new recording (recordNow) goes into the ledger by hand; a second call is adoption written inline again.
        XCTAssertEqual(
            code.components(separatedBy: "ledger.record(").count - 1, 1,
            "WatchLink adds Margins to the ledger outside recordNow; adopt orphans with WatchRecordingFolder.adopt"
        )
    }
}
