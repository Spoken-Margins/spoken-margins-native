import Foundation
import XCTest
@testable import SessionKit

/// #5683: an MP3 or audiobook file shared to Spoken Margins. The share extension copies the file, unread, into the App
/// Group (`SharedAudioHandoffFolder.save`), and the app lists and imports it the next time it comes forward (`pending`,
/// then `delete` once it has an answer). Real temporary folders and files throughout.
final class SharedAudioHandoffFolderTests: XCTestCase {
    private var root: URL!
    private var folder: SharedAudioHandoffFolder!
    private var directory: URL { root.appendingPathComponent("group").appendingPathComponent(SharedAudioHandoffFolder.directoryName) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("audio-handoff-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        folder = SharedAudioHandoffFolder(baseDirectory: root.appendingPathComponent("group"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func source(_ name: String, _ data: Data = Data("ID3 not really audio".utf8)) throws -> URL {
        let provider = root.appendingPathComponent("provider-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: provider, withIntermediateDirectories: true)
        let url = provider.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    // MARK: Which files, and what they are called

    func testWhichNamesAreAudioFiles() {
        let yes = ["a.mp3", "A.MP3", "Episode 12.m4a", "book.M4B", "talk.mp4", "a.b.mp3", "Réunion – équipe.mp3"]
        let no = ["a.wav", "a.pdf", "a.mp3.txt", "a", "", "mp3", ".mp3 ", "a.mp3 ", "a.spokenmargins", "a.vtt"]
        for name in yes { XCTAssertTrue(SharedAudioHandoffFolder.isAudioFile(named: name), name) }
        for name in no { XCTAssertFalse(SharedAudioHandoffFolder.isAudioFile(named: name), name) }
        XCTAssertFalse(SharedAudioHandoffFolder.isAudioFile(named: nil))
    }

    /// The extension hands off exactly what Add from Files sends to the audio import.
    func testTheExtensionTakesTheSameAudioFilesAsAddFromFiles() {
        XCTAssertEqual(SharedAudioHandoffFolder.fileExtensions, AddFromFilesPlan.audioExtensions)
    }

    /// Files and Safari often suggest the name without its extension, and hand over a temporary copy with another name.
    func testTheNameKeptForAShare() {
        let temp = URL(fileURLWithPath: "/private/var/tmp/NSIRD_x/7F3A-1.mp3")
        let cases: [(String?, URL?, String?, String?)] = [
            ("Episode 12.mp3", temp, nil, "Episode 12.mp3"),
            ("Episode 12", temp, nil, "Episode 12.mp3"),
            ("Episode 12", URL(fileURLWithPath: "/tmp/x"), "mp3", "Episode 12.mp3"),
            ("Episode 12", URL(fileURLWithPath: "/tmp/x.M4A"), nil, "Episode 12.m4a"),
            (nil, temp, nil, "7F3A-1.mp3"),
            ("  ", temp, nil, "7F3A-1.mp3"),
            ("Attention Is All You Need (alphaXiv)", nil, "mp3", "Attention Is All You Need (alphaXiv).mp3"),
            ("a/b:c.mp3", nil, nil, "a-b-c.mp3"),
            ("..hidden.mp3", nil, nil, "hidden.mp3"),
            ("notes", URL(fileURLWithPath: "/tmp/notes.pdf"), "pdf", nil),
            (nil, nil, "mp3", nil),
            ("song", URL(fileURLWithPath: "/tmp/song.wav"), "wav", nil),
        ]
        for (suggested, url, fallback, expected) in cases {
            XCTAssertEqual(
                SharedAudioHandoffFolder.fileName(suggestedName: suggested, providerFileURL: url, fallbackExtension: fallback),
                expected, "\(String(describing: suggested)) \(String(describing: url)) \(String(describing: fallback))")
        }
        let long = SharedAudioHandoffFolder.fileName(suggestedName: String(repeating: "é", count: 300), providerFileURL: nil, fallbackExtension: "mp3")
        XCTAssertNotNil(long)
        XCTAssertLessThanOrEqual(long!.utf8.count, 255)
        XCTAssertTrue(long!.hasSuffix(".mp3"))
    }

    // MARK: Round trip

    func testASavedFileIsListedUnderItsOwnNameWithItsExactBytes() throws {
        let bytes = Data((0..<4096).map { UInt8($0 % 251) })
        let id = try folder.save(from: try source("7F3A-1.mp3", bytes), fileName: "Paper audio.mp3")
        let pending = try folder.pending()
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending[0].id, id)
        XCTAssertEqual(pending[0].fileName, "Paper audio.mp3")
        XCTAssertEqual(pending[0].fileURL.lastPathComponent, "Paper audio.mp3", "the importer titles an untagged file from this name")
        XCTAssertEqual(try Data(contentsOf: pending[0].fileURL), bytes)

        folder.delete(pending[0])
        XCTAssertEqual(try folder.pending(), [])
        XCTAssertEqual(names(), [])
        folder.delete(pending[0]) // twice is fine
    }

    func testSeveralSharesDrainOldestFirst() throws {
        try folder.save(from: try source("a.mp3"), fileName: "One.mp3")
        try folder.save(from: try source("b.m4a"), fileName: "Two.m4a")
        try folder.save(from: try source("c.m4b"), fileName: "Three.m4b")
        XCTAssertEqual(try folder.pending().map(\.fileName), ["One.mp3", "Two.m4a", "Three.m4b"])
    }

    func testTheSameNameTwiceIsTwoEntries() throws {
        try folder.save(from: try source("a.mp3", Data("one".utf8)), fileName: "Same.mp3")
        try folder.save(from: try source("a.mp3", Data("two".utf8)), fileName: "Same.mp3")
        let pending = try folder.pending()
        XCTAssertEqual(pending.count, 2)
        XCTAssertEqual(Set(try pending.map { try Data(contentsOf: $0.fileURL) }), [Data("one".utf8), Data("two".utf8)])
    }

    func testAnythingButAudioIsRefusedAndLeavesNothing() throws {
        XCTAssertThrowsError(try folder.save(from: try source("a.pdf"), fileName: "a.pdf")) {
            XCTAssertEqual($0 as? SharedAudioHandoffFolder.SaveError, .unsupportedType)
        }
        XCTAssertThrowsError(try folder.save(from: root.appendingPathComponent("missing.mp3"), fileName: "missing.mp3")) {
            XCTAssertEqual($0 as? SharedAudioHandoffFolder.SaveError, .couldNotCopy)
        }
        let aFolder = root.appendingPathComponent("folder.mp3")
        try FileManager.default.createDirectory(at: aFolder, withIntermediateDirectories: true)
        XCTAssertThrowsError(try folder.save(from: aFolder, fileName: "folder.mp3"))
        XCTAssertThrowsError(try folder.save(from: try source("empty.mp3", Data()), fileName: "empty.mp3")) {
            XCTAssertEqual($0 as? SharedAudioHandoffFolder.SaveError, .emptyFile)
        }
        XCTAssertEqual(try folder.pending(), [])
        XCTAssertTrue(names().allSatisfy { !$0.hasSuffix(".json") })
    }

    // MARK: Half-written and stale entries

    /// A share killed after the copy but before the record: never drained, swept once an hour old.
    func testAnEntryWithNoRecordIsNeverDrainedAndIsSweptLater() throws {
        let id = try folder.save(from: try source("a.mp3"), fileName: "a.mp3")
        try FileManager.default.removeItem(at: directory.appendingPathComponent("\(id).json"))
        XCTAssertEqual(try folder.pending(), [])
        XCTAssertEqual(folder.sweepOrphans(now: Date()), 0, "a fresh copy may still be getting its record")
        XCTAssertEqual(folder.sweepOrphans(now: Date().addingTimeInterval(SharedAudioHandoffFolder.orphanLifetime + 60)), 1)
        XCTAssertEqual(names(), [])
    }

    func testACompleteEntryIsNeverSwept() throws {
        try folder.save(from: try source("a.mp3"), fileName: "a.mp3")
        XCTAssertEqual(folder.sweepOrphans(now: Date().addingTimeInterval(30 * 86_400)), 0)
        XCTAssertEqual(try folder.pending().count, 1)
    }

    func testARecordWhoseBytesAreGoneIsDropped() throws {
        let id = try folder.save(from: try source("a.mp3"), fileName: "a.mp3")
        try FileManager.default.removeItem(at: directory.appendingPathComponent(id))
        XCTAssertEqual(try folder.pending(), [])
        XCTAssertEqual(names(), [])
    }

    func testARecordThisBuildCantReadIsLeftForALaterOne() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{\"version\":9}".utf8).write(to: directory.appendingPathComponent("future.json"))
        XCTAssertEqual(try folder.pending(), [])
        XCTAssertEqual(names(), ["future.json"])
    }

    func testNoFolderYetIsNothingWaiting() throws {
        XCTAssertEqual(try folder.pending(), [])
        XCTAssertEqual(folder.sweepOrphans(), 0)
    }
}

/// #5683 audit on #5684: the drain removes a shared copy only once the file has an answer. A failure of the moment (the
/// store, the disk) keeps it for the next drain, so a share is never lost.
final class SharedAudioHandoffDrainTests: XCTestCase {
    private struct Refused: Error {}
    private struct Momentary: Error {}

    private var root: URL!
    private var folder: SharedAudioHandoffFolder!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("audio-drain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        folder = SharedAudioHandoffFolder(baseDirectory: root.appendingPathComponent("group"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func share(_ name: String) throws {
        let url = root.appendingPathComponent("provider-\(UUID().uuidString)-\(name)")
        try Data(name.utf8).write(to: url)
        try folder.save(from: url, fileName: name)
    }

    private func drain(now: Date = Date(), _ outcome: @escaping (String) throws -> String) async throws -> SharedAudioHandoffDrain.Report {
        try await SharedAudioHandoffDrain.run(
            folder: folder, now: now,
            importFile: { try outcome($0.lastPathComponent) },
            isRefusal: { $0 is Refused })
    }

    func testAddedAndRefusedFilesLeaveAndAMomentaryFailureKeepsTheFile() async throws {
        try share("added.mp3")
        try share("refused.mp3")
        try share("store-failed.mp3")
        let report = try await drain { name in
            switch name {
            case "added.mp3": return "item-1"
            case "refused.mp3": throw Refused()
            default: throw Momentary()
            }
        }
        XCTAssertEqual(report.added, ["item-1"])
        XCTAssertEqual(report.refusals.map(\.fileName), ["refused.mp3"])
        XCTAssertEqual(report.kept.map(\.fileName), ["store-failed.mp3"])
        XCTAssertEqual(try folder.pending().map(\.fileName), ["store-failed.mp3"], "the share whose store write failed is still there")

        // The next drain, with the store working again, adds it.
        let next = try await drain { _ in "item-2" }
        XCTAssertEqual(next.added, ["item-2"])
        XCTAssertEqual(try folder.pending(), [])
    }

    func testAFileThatKeepsFailingIsGivenUpOnAfterAWeek() async throws {
        try share("stuck.mp3")
        let soon = try await drain(now: Date().addingTimeInterval(86_400)) { _ in throw Momentary() }
        XCTAssertEqual(soon.kept.count, 1)
        XCTAssertEqual(try folder.pending().count, 1)
        let late = try await drain(now: Date().addingTimeInterval(SharedAudioHandoffDrain.retryLifetime + 3_600)) { _ in throw Momentary() }
        XCTAssertEqual(late.refusals.map(\.fileName), ["stuck.mp3"])
        XCTAssertEqual(try folder.pending(), [])
    }

    func testNothingWaitingIsAnEmptyReport() async throws {
        let report = try await drain { _ in XCTFail("nothing to import"); return "" }
        XCTAssertTrue(report.added.isEmpty && report.refusals.isEmpty && report.kept.isEmpty)
    }
}
