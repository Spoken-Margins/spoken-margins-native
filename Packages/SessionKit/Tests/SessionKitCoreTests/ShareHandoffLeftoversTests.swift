import Foundation
import XCTest
@testable import SessionKit

/// #6530: what an interrupted share leaves in the App Group (a PDF folder no hand-off record names, a half-copied
/// `.staged` packet) is swept once it is an hour old; anything a pending or failed record names, anything newer, and a
/// finished packet stay. Real temporary folders and files throughout, laid out as the share extension writes them
/// (`SourceLinkHandoffStore.savePDF`, `save`, `quarantine`; `SpokenMarginsPackageHandoffStore.savePackage`).
final class ShareHandoffLeftoversTests: XCTestCase {
    private var root: URL!
    private let fileManager = FileManager.default
    private var pdfs: URL { root.appendingPathComponent("SharedPDFHandoffs") }
    private var pending: URL { root.appendingPathComponent("SourceLinkHandoffs") }
    private var failed: URL { root.appendingPathComponent("FailedSourceLinkHandoffs") }
    private var packets: URL { root.appendingPathComponent("SpokenMarginsPackageHandoffs") }
    private var records: [URL] { [pending, failed] }
    /// A moment past the lifetime of anything the test is about to write. Computed when read, not stored: XCTest builds
    /// every test case of a run up front, so a stored `Date()` can be minutes older than the files a later test writes.
    private var later: Date { Date().addingTimeInterval(ShareHandoffLeftovers.lifetime + 60) }

    override func setUpWithError() throws {
        root = fileManager.temporaryDirectory.appendingPathComponent("share-leftovers-\(UUID().uuidString)")
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fileManager.removeItem(at: root)
    }

    /// A PDF copied the way `savePDF` copies one: `SharedPDFHandoffs/<UUID>/<name>.pdf`. Returns its file URL.
    @discardableResult
    private func copiedPDF(_ name: String = "Report.pdf") throws -> URL {
        let folder = pdfs.appendingPathComponent(UUID().uuidString)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try Data("%PDF-1.7 not really a pdf".utf8).write(to: url)
        return url
    }

    /// A record shaped as `SourceLinkHandoffStore.save` writes one (pretty-printed, sorted keys, escaped slashes).
    private func record(in folder: URL, id: String, naming pdf: URL, failedRecord: Bool = false) throws {
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        let handoff: [String: Any] = [
            "id": id, "inputURL": pdf.absoluteString, "schemaVersion": "source-link-handoff.v1",
            "sourceSurface": "share_sheet_pdf_file", "startSession": true,
        ]
        let body: [String: Any] = failedRecord
            ? ["id": id, "handoff": handoff, "reason": "Could not read", "failedAt": 0]
            : handoff
        let data = try JSONSerialization.data(withJSONObject: body, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: folder.appendingPathComponent(id).appendingPathExtension("json"))
    }

    private func pdfFolders() -> [String] {
        ((try? fileManager.contentsOfDirectory(atPath: pdfs.path)) ?? []).sorted()
    }

    private func packetNames() -> [String] {
        ((try? fileManager.contentsOfDirectory(atPath: packets.path)) ?? []).sorted()
    }

    // MARK: PDFs

    func testAnOldPDFNoRecordNamesIsSwept() throws {
        try copiedPDF()
        XCTAssertEqual(ShareHandoffLeftovers.sweepUnnamedPDFFolders(in: pdfs, namedIn: records, now: later), 1)
        XCTAssertEqual(pdfFolders(), [])
    }

    func testAPDFStillBeingHandedOffIsKept() throws {
        try copiedPDF()
        XCTAssertEqual(ShareHandoffLeftovers.sweepUnnamedPDFFolders(in: pdfs, namedIn: records, now: Date()), 0,
                       "the extension writes its record just after the copy")
        XCTAssertEqual(pdfFolders().count, 1)
    }

    func testAPDFAPendingRecordNamesIsKeptHowEverOld() throws {
        let pdf = try copiedPDF("Waiting for the network.pdf")
        try record(in: pending, id: "source-link-1", naming: pdf)
        XCTAssertEqual(ShareHandoffLeftovers.sweepUnnamedPDFFolders(in: pdfs, namedIn: records, now: later.addingTimeInterval(30 * 86_400)), 0)
        XCTAssertTrue(fileManager.fileExists(atPath: pdf.path))
    }

    func testAPDFAFailedRecordNamesIsKeptForItsRetry() throws {
        let pdf = try copiedPDF()
        try record(in: failed, id: "source-link-2", naming: pdf, failedRecord: true)
        XCTAssertEqual(ShareHandoffLeftovers.sweepUnnamedPDFFolders(in: pdfs, namedIn: records, now: later), 0)
        XCTAssertTrue(fileManager.fileExists(atPath: pdf.path))
    }

    func testOnlyTheUnnamedOneOfSeveralGoes() throws {
        let kept = try copiedPDF("Kept.pdf")
        let retried = try copiedPDF("Retried.pdf")
        let stranded = try copiedPDF("Stranded.pdf")
        try record(in: pending, id: "a", naming: kept)
        try record(in: failed, id: "b", naming: retried, failedRecord: true)
        XCTAssertEqual(ShareHandoffLeftovers.sweepUnnamedPDFFolders(in: pdfs, namedIn: records, now: later), 1)
        XCTAssertTrue(fileManager.fileExists(atPath: kept.path))
        XCTAssertTrue(fileManager.fileExists(atPath: retried.path))
        XCTAssertFalse(fileManager.fileExists(atPath: stranded.deletingLastPathComponent().path))
    }

    func testARecordThatWontDecodeStillKeepsTheFolderItNames() throws {
        let pdf = try copiedPDF()
        try fileManager.createDirectory(at: pending, withIntermediateDirectories: true)
        let folderName = pdf.deletingLastPathComponent().lastPathComponent
        try Data("{\"inputURL\": \"file:///x/SharedPDFHandoffs/\(folderName)/Re".utf8)
            .write(to: pending.appendingPathComponent("torn.json"))
        XCTAssertEqual(ShareHandoffLeftovers.sweepUnnamedPDFFolders(in: pdfs, namedIn: records, now: later), 0)
    }

    func testARecordFolderThatCantBeListedSweepsNothing() throws {
        try copiedPDF()
        try Data("not a folder".utf8).write(to: pending) // a file where the record folder should be
        XCTAssertEqual(ShareHandoffLeftovers.sweepUnnamedPDFFolders(in: pdfs, namedIn: records, now: later), 0)
        XCTAssertEqual(pdfFolders().count, 1)
    }

    func testNoPDFFolderIsNothingToDo() {
        XCTAssertEqual(ShareHandoffLeftovers.sweepUnnamedPDFFolders(in: pdfs, namedIn: records, now: later), 0)
    }

    func testAFolderWithAFreshFileInsideIsKept() throws {
        let pdf = try copiedPDF()
        let folder = pdf.deletingLastPathComponent()
        let old = Date().addingTimeInterval(-2 * ShareHandoffLeftovers.lifetime)
        try fileManager.setAttributes([.modificationDate: old], ofItemAtPath: folder.path)
        XCTAssertEqual(ShareHandoffLeftovers.sweepUnnamedPDFFolders(in: pdfs, namedIn: records, now: Date()), 0,
                       "a copy still writing its file is not a leftover")
        try fileManager.setAttributes([.modificationDate: old], ofItemAtPath: pdf.path)
        XCTAssertEqual(ShareHandoffLeftovers.sweepUnnamedPDFFolders(in: pdfs, namedIn: records, now: Date()), 1)
    }

    // MARK: Packets

    func testAnOldStagedPacketIsSweptAndAFinishedOneStays() throws {
        try fileManager.createDirectory(at: packets, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        try Data("half a zip".utf8).write(to: packets.appendingPathComponent(".\(id).staged"))
        try Data("a whole zip".utf8).write(to: packets.appendingPathComponent("\(UUID().uuidString.lowercased()).spokenmargins"))
        XCTAssertEqual(ShareHandoffLeftovers.sweepStagedPackets(in: packets, now: Date()), 0, "a copy may be under way")
        XCTAssertEqual(ShareHandoffLeftovers.sweepStagedPackets(in: packets, now: later), 1)
        XCTAssertEqual(packetNames().count, 1)
        XCTAssertTrue(packetNames()[0].hasSuffix(".spokenmargins"))
    }

    func testWhichNamesAreStagedPackets() {
        for name in [".abc-123.staged", ".a.staged"] { XCTAssertTrue(ShareHandoffLeftovers.isStagedPacketName(name), name) }
        for name in ["abc.staged", "..staged", ".staged", "abc.spokenmargins", ".abc.spokenmargins", ".abc.staged.json", ""] {
            XCTAssertFalse(ShareHandoffLeftovers.isStagedPacketName(name), name)
        }
    }
}
