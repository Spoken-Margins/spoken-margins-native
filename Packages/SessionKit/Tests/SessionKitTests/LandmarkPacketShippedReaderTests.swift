import Foundation
import SessionKit
import SessionKitSharing
import ShippedPacketReader
import XCTest

/// A packet carrying the optional landmark part (#6017) must still import in the last shipped builds, which skip
/// optional artifacts they don't know, and it must name no new required capability.
final class LandmarkPacketShippedReaderTests: XCTestCase {
    private var root: URL!
    private let createdAt = Date(timeIntervalSince1970: 1_777_000_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LandmarkShipped-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Eight seconds of stepped tones at 8 kHz: enough landmarks for a usable clip.
    private func tones(seed: Int) -> [Float] {
        var state = UInt32(truncatingIfNeeded: seed &* 2_654_435_761 &+ 1)
        var samples: [Float] = []
        samples.reserveCapacity(64_000)
        while samples.count < 64_000 {
            state = state &* 1_664_525 &+ 1_013_904_223
            let frequency = 200 + Double(state % 3_000)
            for n in 0..<1_200 where samples.count < 64_000 {
                samples.append(Float(0.4 * sin(2 * Double.pi * frequency * Double(n) / 8_000)))
            }
        }
        return samples
    }

    func testAPacketWithLandmarkClipsOpensInTheShippedBuild() throws {
        let pair = LandmarkClipPair(
            clip: try XCTUnwrap(LandmarkClip.make(samples: tones(seed: 1), startMs: 592_000)),
            after: LandmarkClip.make(samples: tones(seed: 2), startMs: 600_000)
        )
        let selection = ReviewedInterjectionSelection(
            packageScopedId: "margin-0001",
            revision: InterjectionShareRevision(
                id: "rev-1", interjectionId: "ij-1", itemId: "episode",
                sessionId: "session-11111111-1111-1111-1111-111111111111", createdAt: createdAt,
                approvedTranscript: "A thought at ten minutes.", anchorBefore: "", anchorAfter: "", status: .senderApproved
            ),
            anchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 600_000),
            representation: .textOnly,
            landmarkClips: pair
        )
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "landmark-shipped", createdAt: createdAt,
            item: SharedItemIdentity(itemType: .podcast, canonicalURL: "https://podcasts.example.com/show", title: "A show"),
            itemTransportSelection: .reference, selections: [selection]
        )
        let descriptor = try XCTUnwrap(prepared.manifest.artifacts.first { $0.kind == SpokenMarginsArtifactKind.landmarkFingerprints })
        XCTAssertFalse(descriptor.required, "a required part would lock the shipped builds out")
        XCTAssertEqual(prepared.manifest.requiredCapabilities, [SharedCommentaryLayerArtifact.schemaVersion])

        // exportPacket imports it with the frozen Build 29 reader and checks every Margin arrived.
        try exportPacket(prepared, to: root.appendingPathComponent("landmarks.spokenmargins"))
    }
}
