import Foundation
import SessionKit
import SessionKitSharing
import XCTest
import ZIPFoundation

/// The packet reader's gates, run on Linux with every pull request. The fuller set (PacketReaderRejectionTests,
/// SharingTests) is in SessionKitTests, which only a Mac runs: in the merge queue for a change to sharing or storage
/// code, and otherwise on `main` afterwards. These bring the check forward to the pull request, and add the one gate
/// no test held: a packet that needs a capability this reader does not know is refused. Each test builds a real
/// packet with the real writer, changes the raw zip in one way and reads it with the real reader.
final class PacketReaderGateTests: XCTestCase {
    private let created = Date(timeIntervalSince1970: 1_777_000_000)
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PacketReaderGateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func goodPacketEntries() throws -> [(path: String, data: Data)] {
        let item = SharedItemIdentity(itemType: .text, canonicalURL: "https://example.com/article", title: "A Useful Article")
        let revision = InterjectionShareRevision(
            id: "revision-approved", interjectionId: "private-note", itemId: "private-item",
            sessionId: "private-session", createdAt: created, approvedTranscript: "A sender-reviewed thought.",
            anchorBefore: "Before this passage.", anchorAfter: "After this passage.", status: .senderApproved
        )
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-article-001", createdAt: created, item: item, itemTransportSelection: .reference,
            selections: [.init(
                packageScopedId: "margin-001", revision: revision,
                anchor: .init(anchorType: .text, exactText: "The durable idea that prompted this note."),
                representation: .textOnly
            )],
            senderDisplayLabel: "A Friend", suggestedRevealMode: .companion
        )
        let url = root.appendingPathComponent("good-\(UUID().uuidString).spokenmargins")
        _ = try SpokenMarginsPackageArchive.write(prepared, to: url)
        let archive = try Archive(url: url, accessMode: .read)
        return try archive.map { entry in
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            return (entry.path, data)
        }
    }

    private func writeArchive(_ entries: [(path: String, data: Data)], to url: URL) throws {
        let archive = try Archive(url: url, accessMode: .create)
        for (path, data) in entries {
            try archive.addEntry(
                with: path, type: .file, uncompressedSize: Int64(data.count),
                modificationDate: Date(timeIntervalSince1970: 315_532_800), permissions: 0o644,
                compressionMethod: path.hasPrefix("assets/") ? .none : .deflate
            ) { position, size in
                let start = Int(position)
                guard start < data.count else { return Data() }
                return data.subdata(in: start..<min(data.count, start + size))
            }
        }
    }

    private func read(_ entries: [(path: String, data: Data)]) throws -> VerifiedSpokenMarginsPackage {
        let url = root.appendingPathComponent("packet-\(UUID().uuidString).spokenmargins")
        try writeArchive(entries, to: url)
        return try SpokenMarginsPackageArchive.read(from: url, extractingAssetsTo: root.appendingPathComponent("out-\(UUID().uuidString)"))
    }

    private func assertReadFails(
        _ entries: [(path: String, data: Data)], with expected: SpokenMarginsPackageArchiveError, _ message: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertThrowsError(try read(entries), message, file: file, line: line) {
            XCTAssertEqual($0 as? SpokenMarginsPackageArchiveError, expected, message, file: file, line: line)
        }
    }

    /// The manifest of a good packet with one top-level field changed, as JSON.
    private func entries(_ good: [(path: String, data: Data)], changingManifest change: (inout [String: Any]) -> Void) throws -> [(path: String, data: Data)] {
        let manifest = try XCTUnwrap(good.first { $0.path == "manifest.json" })
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: manifest.data) as? [String: Any])
        change(&object)
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return good.filter { $0.path != "manifest.json" } + [("manifest.json", data)]
    }

    func testTheGoodPacketReadsSoTheOthersFailForWhatWasChanged() throws {
        let verified = try read(try goodPacketEntries())
        XCTAssertEqual(verified.manifest.packageId, "package-article-001")
        XCTAssertEqual(verified.commentaryLayers.first?.interjections.map(\.packageScopedId), ["margin-001"])
    }

    /// A packet from a later build that needs something this build does not have must say so ("needs a newer app"),
    /// never open as if it were understood. This is the rule that lets a new build add a feature to packets.
    func testAPacketThatRequiresACapabilityThisBuildLacksIsRefusedByName() throws {
        let good = try goodPacketEntries()
        let future = try entries(good) { manifest in
            let known = manifest["requiredCapabilities"] as? [String] ?? []
            manifest["requiredCapabilities"] = known + ["spoken-margins.future-feature.v9"]
        }
        assertReadFails(future, with: .unsupportedRequiredCapability("spoken-margins.future-feature.v9"),
                        "an unknown required capability")
    }

    /// Checked twice in the reader (the manifest's shape, then its fields), so this pins the outcome, not one line.
    func testAPacketWithAnotherManifestSchemaIsRefusedByName() throws {
        let good = try goodPacketEntries()
        let future = try entries(good) { $0["schemaVersion"] = "spoken-margins.package.v99" }
        assertReadFails(future, with: .unsupportedSchema("spoken-margins.package.v99"), "an unknown manifest schema")
    }

    func testTheSameEntryTwiceIsRefused() throws {
        let good = try goodPacketEntries()
        let artifact = try XCTUnwrap(good.first { $0.path.hasPrefix("artifacts/") })
        assertReadFails(good + [(artifact.path, Data("{}".utf8))], with: .duplicateEntry(artifact.path), "a repeated artifact")
    }

    func testAnEntryTheManifestDoesNotDeclareIsRefused() throws {
        let good = try goodPacketEntries()
        assertReadFails(good + [("artifacts/undeclared.json", Data("{}".utf8))],
                        with: .invalidManifest("declared entries do not match archive"), "an extra artifact")
    }

    func testAnEntryOutsideTheAllowedPathsIsRefusedByName() throws {
        let good = try goodPacketEntries()
        for path in ["scripts/run.sh", "artifacts/../escape.json", "assets/audio/voice.mp3"] {
            assertReadFails(good + [(path, Data("x".utf8))], with: .invalidEntry(path), "\(path) must be refused")
        }
    }

    func testAChangedArtifactIsRefused() throws {
        let good = try goodPacketEntries()
        let artifact = try XCTUnwrap(good.first { $0.path.hasPrefix("artifacts/") })
        var changed = artifact.data
        changed.append(contentsOf: Data(" ".utf8))
        assertReadFails(good.filter { $0.path != artifact.path } + [(artifact.path, changed)], with: .invalidDigest, "a changed artifact")
    }

    /// An entry that inflates to far more than it holds is refused before it is read in (a "zip bomb").
    func testAnEntryThatInflatesOverAHundredTimesIsRefused() throws {
        let good = try goodPacketEntries()
        let path = "artifacts/bomb.json"
        assertReadFails(good + [(path, Data(count: 2 * 1_024 * 1_024))], with: .excessiveCompression(path), "a runaway ratio")
    }
}
