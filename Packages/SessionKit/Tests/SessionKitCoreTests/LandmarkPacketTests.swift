import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import XCTest

/// The optional landmark part (#6017) travels in a real packet: the builder writes it only when a Margin has clips, the
/// archive reads it back, and the importer keeps each Margin's clips in a real SQLite Library. A part this build can't
/// use is skipped, never a reason to refuse the friend's Margins. (The frozen Build 29 reader's view is in
/// SessionKitTests/LandmarkPacketShippedReaderTests.)
final class LandmarkPacketTests: XCTestCase {
    private var root: URL!
    private var store: SQLiteSessionStore!
    private let createdAt = Date(timeIntervalSince1970: 1_777_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LandmarkPacket-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: root.appendingPathComponent("listener.sqlite").path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private let pair = LandmarkClipPair(
        clip: LandmarkClip.make(samples: LandmarkTestAudio.tones(seed: 1, seconds: 8), startMs: 592_000)!,
        after: LandmarkClip.make(samples: LandmarkTestAudio.tones(seed: 2, seconds: 8), startMs: 600_000)
    )

    private func prepared(clips: [LandmarkClipPair?]) throws -> PreparedSpokenMarginsPackage {
        let selections = clips.enumerated().map { index, pair in
            ReviewedInterjectionSelection(
                packageScopedId: String(format: "margin-%04d", index + 1),
                revision: InterjectionShareRevision(
                    id: "rev-\(index)", interjectionId: "ij-\(index)", itemId: "episode", sessionId: "s", createdAt: createdAt,
                    approvedTranscript: "Margin \(index)", anchorBefore: "", anchorAfter: "", status: .senderApproved
                ),
                anchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 600_000 + index * 60_000),
                representation: .textOnly,
                landmarkClips: pair
            )
        }
        return try SpokenMarginsPackageBuilder.prepare(
            packageId: "landmarks", createdAt: createdAt,
            item: SharedItemIdentity(itemType: .podcast, canonicalURL: "https://podcasts.example.com/show", title: "A show"),
            itemTransportSelection: .reference, selections: selections
        )
    }

    private func importMargins(_ prepared: PreparedSpokenMarginsPackage) throws -> (VerifiedSpokenMarginsPackage, [ImportedCommentaryInterjection]) {
        let url = root.appendingPathComponent("\(UUID().uuidString).spokenmargins")
        _ = try SpokenMarginsPackageArchive.write(prepared, to: url)
        let contents = try SpokenMarginsPackageArchive.read(from: url, extractingAssetsTo: root.appendingPathComponent(UUID().uuidString, isDirectory: true))
        _ = try SpokenMarginsPackageImporter.importPackage(contents, itemId: "episode", importedAt: createdAt, repository: store)
        let margins = try store.loadImportedCommentaryLayers(itemId: "episode").flatMap { try store.loadImportedCommentaryInterjections(layerId: $0.id) }
        return (contents, margins)
    }

    func testClipsTravelAsAnOptionalPartAndArriveOnEachMargin() throws {
        let packet = try prepared(clips: [pair, nil])
        let descriptor = try XCTUnwrap(packet.manifest.artifacts.first { $0.kind == SpokenMarginsArtifactKind.landmarkFingerprints })
        XCTAssertFalse(descriptor.required)
        XCTAssertEqual(descriptor.path, "artifacts/landmark-fingerprints.json")
        XCTAssertEqual(packet.manifest.requiredCapabilities, [SharedCommentaryLayerArtifact.schemaVersion], "no new required capability")

        let (_, margins) = try importMargins(packet)
        let byId = Dictionary(uniqueKeysWithValues: margins.map { ($0.packageScopedId, $0) })
        XCTAssertEqual(byId["margin-0001"]?.landmarkClips, pair)
        XCTAssertNil(byId["margin-0002"]?.landmarkClips)
    }

    func testAPacketWithoutClipsHasNoPart() throws {
        let packet = try prepared(clips: [nil, nil])
        XCTAssertFalse(packet.manifest.artifacts.contains { $0.kind == SpokenMarginsArtifactKind.landmarkFingerprints })
    }

    func testAPartThisBuildCantUseIsSkippedAndTheMarginsStillArrive() throws {
        let packet = try prepared(clips: [pair])
        func replacing(_ body: String) -> PreparedSpokenMarginsPackage {
            var data = packet.artifactData
            data[LandmarkFingerprintArtifact.path] = Data(body.utf8)
            return PreparedSpokenMarginsPackage(manifest: packet.manifest, artifactData: data, assetFiles: packet.assetFiles)
        }
        let (contents, margins) = try importMargins(replacing(#"{"id":"landmark-fingerprints","schemaVersion":"spoken-margins.landmark-fingerprints.v1","algorithm":"sm-landmark-v9","margins":[]}"#))
        XCTAssertNotNil(contents.landmarkFingerprints, "read, but its algorithm is unknown")
        XCTAssertEqual(margins.count, 1)
        XCTAssertNil(margins.first?.landmarkClips)

        let (broken, more) = try importMargins(replacing("not json"))
        XCTAssertNil(broken.landmarkFingerprints)
        XCTAssertFalse(more.isEmpty)
    }

    func testAnEntryWithABadAfterClipIsDroppedWhole() {
        let bad = LandmarkClip(clipStartMs: 600_000, clipEndMs: 601_000, hashes: pair.clip.hashes) // one second
        let artifact = LandmarkFingerprintArtifact(margins: [
            .init(packageScopedId: "a", clip: pair.clip, after: bad),
            .init(packageScopedId: "b", clip: pair.clip, after: pair.after),
            .init(packageScopedId: "b", clip: bad),
        ])
        let usable = artifact.usableEntries()
        XCTAssertNil(usable["a"])
        XCTAssertEqual(usable["b"]?.after, pair.after, "the first entry for a Margin wins")
    }
}
