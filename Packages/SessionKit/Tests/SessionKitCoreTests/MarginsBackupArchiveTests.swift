import Foundation
@testable import SessionKitSharing
import SessionKitTestInputs
import XCTest
import ZIPFoundation

/// The web's "Back up all Margins" `.zip` opened on the iPhone (#4719): every packet comes out and reads with the app's
/// own packet reader, other files are skipped, and the `.zip` is held to the packet reader's zip-bomb limits.
final class MarginsBackupArchiveTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appending(path: "MarginsBackupArchiveTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func webPacket(_ name: String) throws -> Data {
        try Data(contentsOf: TestInputs.url(.contracts, "fixtures/web-packets/\(name)"))
    }

    /// A `.zip` laid out as the web's backup writes it: stored entries, packets at the top level (`backup.ts`).
    private func backup(_ entries: [(path: String, data: Data)], compression: CompressionMethod = .none) throws -> URL {
        let url = scratch.appending(path: "Spoken-Margins-backup-2026-12-06.zip")
        let archive = try Archive(url: url, accessMode: .create)
        for entry in entries {
            try archive.addEntry(with: entry.path, type: .file, uncompressedSize: Int64(entry.data.count),
                                 compressionMethod: compression) { position, size in
                entry.data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        return url
    }

    func testEveryWebPacketInTheBackupComesOutAndReadsWithThePacketReader() throws {
        let written = try webPacket("web-written.spokenmargins")
        let placeholder = try webPacket("web-voice-placeholder.spokenmargins")
        let zip = try backup([
            ("Episode-1-example-episode.spokenmargins", written),
            ("Episode-2-another-episode.spokenmargins", placeholder),
            // An older backup's loose audio (#3025) is skipped, as the web's reader skips it.
            ("Voice Margins without words/margin-1.m4a", Data(repeating: 7, count: 64)),
        ])
        let packets = try MarginsBackupArchive.extractPackets(from: zip, into: scratch.appending(path: "out"))
        XCTAssertEqual(packets.map(\.name), ["Episode 1 example episode", "Episode 2 another episode"])
        XCTAssertEqual(try Data(contentsOf: packets[0].url), written)
        XCTAssertEqual(try Data(contentsOf: packets[1].url), placeholder)
        for (index, packet) in packets.enumerated() {
            let read = try SpokenMarginsPackageArchive.read(
                from: packet.url, extractingAssetsTo: scratch.appending(path: "assets-\(index)"))
            XCTAssertNotNil(read.manifest.contentDigest)
        }
    }

    func testAPacketInAFolderStillComesOutAndItsPathNamesNothingOnDisk() throws {
        let zip = try backup([("../../escape/Episode-9.spokenmargins", try webPacket("web-written.spokenmargins"))])
        let out = scratch.appending(path: "out")
        let packets = try MarginsBackupArchive.extractPackets(from: zip, into: out)
        XCTAssertEqual(packets.map(\.name), ["Episode 9"])
        XCTAssertEqual(packets[0].url.deletingLastPathComponent().standardizedFileURL.path, out.standardizedFileURL.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch.deletingLastPathComponent().appending(path: "escape").path))
    }

    func testAMacsResourceCopiesAreSkippedNotReportedAsPackets() throws {
        let zip = try backup([
            ("Backup/Episode-1.spokenmargins", try webPacket("web-written.spokenmargins")),
            ("__MACOSX/Backup/._Episode-1.spokenmargins", Data(repeating: 0, count: 82)),
            ("Backup/._Episode-1.spokenmargins", Data(repeating: 0, count: 82)),
        ])
        let packets = try MarginsBackupArchive.extractPackets(from: zip, into: scratch.appending(path: "out"))
        XCTAssertEqual(packets.map(\.name), ["Episode 1"])
    }

    func testTheListenerIsToldWhyTheBackupDidNotOpen() {
        XCTAssertEqual(MarginsBackupArchive.listenerMessage(for: MarginsBackupArchive.Failure.noPackets), "This file has no Margins in it.")
        XCTAssertEqual(MarginsBackupArchive.listenerMessage(for: CocoaError(.fileReadNoSuchFile)),
                       "This backup couldn’t be read. If it’s in iCloud Drive, let it download, then open it again.")
    }

    func testAZipWithNoPacketSaysSo() throws {
        let zip = try backup([("notes.txt", Data("hello".utf8))])
        XCTAssertThrowsError(try MarginsBackupArchive.extractPackets(from: zip, into: scratch.appending(path: "out"))) {
            XCTAssertEqual($0 as? MarginsBackupArchive.Failure, .noPackets)
        }
    }

    func testAFileThatIsNotAZipIsUnreadable() throws {
        let url = scratch.appending(path: "broken.zip")
        try Data("not a zip at all".utf8).write(to: url)
        XCTAssertThrowsError(try MarginsBackupArchive.extractPackets(from: url, into: scratch.appending(path: "out"))) {
            XCTAssertEqual($0 as? MarginsBackupArchive.Failure, .unreadable)
        }
    }

    func testAPacketSqueezedPastThePacketReadersRatioIsRefused() throws {
        // 2 MB of zeros deflates far past 100:1, the ratio the packet reader refuses (#946).
        let zip = try backup([("bomb.spokenmargins", Data(count: 2 * 1_024 * 1_024))], compression: .deflate)
        XCTAssertThrowsError(try MarginsBackupArchive.extractPackets(from: zip, into: scratch.appending(path: "out"))) {
            XCTAssertEqual($0 as? MarginsBackupArchive.Failure, .excessiveCompression("bomb.spokenmargins"))
        }
    }

    func testOnlyAZipIsACandidate() {
        XCTAssertTrue(MarginsBackupArchive.isCandidate(URL(fileURLWithPath: "/tmp/Spoken-Margins-backup-2026-12-06.ZIP")))
        XCTAssertFalse(MarginsBackupArchive.isCandidate(URL(fileURLWithPath: "/tmp/Episode-1.spokenmargins")))
        XCTAssertFalse(MarginsBackupArchive.isCandidate(URL(fileURLWithPath: "/tmp/zip")))
    }

    func testDisplayNames() {
        XCTAssertEqual(MarginsBackupArchive.displayName(forEntryPath: "Episode-1-example-episode.spokenmargins"), "Episode 1 example episode")
        XCTAssertEqual(MarginsBackupArchive.displayName(forEntryPath: "a/b/Show-Name.SPOKENMARGINS"), "Show Name")
        XCTAssertEqual(MarginsBackupArchive.displayName(forEntryPath: ".spokenmargins"), "A Margins file")
    }

    func testTheSummaryCountsWhatWasAddedWhatWasThereWhatIsNextAndNamesEachFailure() {
        XCTAssertEqual(
            MarginsBackupImportSummary.text(for: [
                .added(itemId: "a", newMarginCount: 3), .added(itemId: "b", newMarginCount: 1),
                .added(itemId: "c", newMarginCount: 0), .alreadyIn(itemId: "d"),
                .needsReview, .failed(title: "Episode 4", reason: "This file needs a newer version of Spoken Margins."),
            ]),
            "Added 4 Margins on 2 episodes from your backup. 2 episodes were already in your Library. "
                + "1 more opens next. "
                + "“Episode 4” couldn’t be added. This file needs a newer version of Spoken Margins."
        )
        XCTAssertEqual(MarginsBackupImportSummary.text(for: [.added(itemId: "a", newMarginCount: 1)]), "Added 1 Margin on 1 episode from your backup.")
        XCTAssertEqual(MarginsBackupImportSummary.text(for: [.alreadyIn(itemId: "a")]), "1 episode was already in your Library.")
        XCTAssertEqual(MarginsBackupImportSummary.text(for: []), "Nothing in this backup could be added.")
    }

    /// The web writes one packet per 50 Margins, so an episode with 60 comes in two packets (#5865 audit).
    func testAnEpisodeInSeveralPacketsCountsOnce() {
        XCTAssertEqual(
            MarginsBackupImportSummary.text(for: [.added(itemId: "a", newMarginCount: 50), .added(itemId: "a", newMarginCount: 10)]),
            "Added 60 Margins on 1 episode from your backup.")
        XCTAssertEqual(
            MarginsBackupImportSummary.text(for: [.alreadyIn(itemId: "a"), .alreadyIn(itemId: "a")]),
            "1 episode was already in your Library.")
        XCTAssertEqual(
            MarginsBackupImportSummary.text(for: [.alreadyIn(itemId: "a"), .added(itemId: "a", newMarginCount: 10)]),
            "Added 10 Margins on 1 episode from your backup.")
    }
}
