#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import SessionKit
import SessionKitSharing
import XCTest
import ZIPFoundation

/// Two reader gates that the packet's content digest hides (#7263). A packet changed by hand usually fails the digest
/// anyway, so each test here re-seals the changed packet with a correct digest: only the gate under test can refuse it.
final class PacketSealTests: XCTestCase {
    private var root: URL!
    private let created = Date(timeIntervalSince1970: 1_777_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PacketSealTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Without this, a wrong seal would make the tests below pass for the digest's reason, not their own.
    func testResealingAnUnchangedPacketGivesItsOwnDigestAndItStillReads() throws {
        let entries = try voicePacket()
        let resealed = try reseal(entries)
        XCTAssertEqual(try manifest(resealed).contentDigest, try manifest(entries).contentDigest)
        XCTAssertEqual(try read(resealed).commentaryLayers.first?.interjections.map(\.packageScopedId), ["margin-0001"])
    }

    func testVoiceAudioThatDoesNotMatchItsHashIsRefused() throws {
        var entries = try voicePacket()
        let index = try XCTUnwrap(entries.firstIndex { $0.path.hasPrefix("assets/audio/") })
        // The same length, one byte different: the declared size still agrees, and only the hash does not.
        let middle = entries[index].data.count / 2
        entries[index].data[middle] ^= 0xff

        XCTAssertThrowsError(try read(try reseal(entries))) {
            XCTAssertEqual($0 as? SpokenMarginsPackageArchiveError, .invalidDigest)
        }
    }

    func testAPacketThatDoesNotProveEachRedactionIsRefused() throws {
        let good = try voicePacket()
        let flags = [
            "rawAudioOmitted", "rawTranscriptOmitted", "itemAudioOmitted", "diagnosticsOmitted",
            "filesystemPathsOmitted", "unrelatedTurnsOmitted", "privateRepresentationsOmitted"
        ]
        for flag in flags {
            var entries = good
            let index = try XCTUnwrap(entries.firstIndex { $0.path == "manifest.json" })
            var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: entries[index].data) as? [String: Any])
            var redactions = try XCTUnwrap(object["redactions"] as? [String: Any])
            XCTAssertEqual(redactions[flag] as? Bool, true, flag)
            redactions[flag] = false
            object["redactions"] = redactions
            entries[index].data = try JSONSerialization.data(withJSONObject: object)

            XCTAssertThrowsError(try read(try reseal(entries)), flag) {
                XCTAssertEqual($0 as? SpokenMarginsPackageArchiveError,
                               .invalidManifest("sender or redaction fields are invalid"), flag)
            }
        }
    }

    // MARK: Packets

    private typealias Entry = (path: String, data: Data)

    private func voicePacket() throws -> [Entry] {
        let clip = root.appendingPathComponent("clip.m4a")
        try writeClip(to: clip)
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-voice", createdAt: created,
            item: SharedItemIdentity(itemType: .podcast, canonicalURL: "https://podcasts.example.com/e/1", title: "Harbour Lights"),
            itemTransportSelection: .reference,
            selections: [.init(
                packageScopedId: "margin-0001",
                revision: InterjectionShareRevision(
                    id: "revision-1", interjectionId: "note-1", itemId: "their-item", sessionId: "their-session",
                    createdAt: created, approvedTranscript: "A spoken thought.", anchorBefore: "", anchorAfter: "",
                    status: .senderApproved),
                anchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 60_000),
                representation: .originalAudio(sourceURL: clip, durationMs: 1_000))],
            senderDisplayLabel: "A Friend")
        let url = root.appendingPathComponent("voice.spokenmargins")
        _ = try SpokenMarginsPackageArchive.write(prepared, to: url)
        let archive = try Archive(url: url, accessMode: .read)
        return try archive.map { entry in
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            return (entry.path, data)
        }
    }

    /// Where AudioToolbox exists the reader opens the recording, so it must be real audio; elsewhere the reader checks
    /// only the `ftyp` header.
    private func writeClip(to url: URL) throws {
        #if canImport(AVFoundation)
        let sampleRate = 44_100.0
        let audioFile = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000
        ])
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let frames = AVAudioFrameCount(sampleRate)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        try audioFile.write(from: buffer)
        #else
        let header: [UInt8] = [0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x4D, 0x34, 0x41, 0x20, 0, 0, 0, 0]
        try (Data(header) + Data("a spoken thought".utf8)).write(to: url)
        #endif
    }

    private func manifest(_ entries: [Entry]) throws -> SpokenMarginsPackageManifest {
        try SpokenMarginsPackageArchive.decodeManifest(try XCTUnwrap(entries.first { $0.path == "manifest.json" }).data)
    }

    /// The reader's own digest: the manifest without it, then every other entry in path order, preview first.
    private func reseal(_ entries: [Entry]) throws -> [Entry] {
        var sealed = try manifest(entries)
        sealed.contentDigest = nil
        var hasher = SHA256()
        hasher.update(data: try SpokenMarginsPackageArchive.encodeManifest(sealed))
        let others = entries.filter { $0.path != "manifest.json" && $0.path != "preview.md" }.sorted { $0.path < $1.path }
        for entry in entries.filter({ $0.path == "preview.md" }) + others {
            hasher.update(data: Data(entry.path.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(SHA256.hash(data: entry.data)))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(String(entry.data.count).utf8))
            hasher.update(data: Data([0]))
        }
        sealed.contentDigest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let data = try SpokenMarginsPackageArchive.encodeManifest(sealed)
        return entries.map { $0.path == "manifest.json" ? ($0.path, data) : $0 }
    }

    private func read(_ entries: [Entry]) throws -> VerifiedSpokenMarginsPackage {
        let url = root.appendingPathComponent("packet-\(UUID().uuidString).spokenmargins")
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
        return try SpokenMarginsPackageArchive.read(
            from: url, extractingAssetsTo: root.appendingPathComponent("out-\(UUID().uuidString)"))
    }
}
