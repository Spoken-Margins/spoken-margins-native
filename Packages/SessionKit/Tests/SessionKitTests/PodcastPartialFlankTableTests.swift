import Foundation
import SessionKit
@testable import SessionKitAudio
import XCTest

/// A friend's podcast Margin can carry one signature per flank, or two (the playback pair and the
/// source-window pair, #871). When only one flank matches the recipient's copy (a different ad on the
/// other side), the Margin takes the partial-flank path whatever the number of variants. The neighbour
/// check (`corroboratePartialFlanks`) still decides whether it is placed.
final class PodcastPartialFlankTableTests: XCTestCase {
    private static let pre = 12_500
    private static let post = -500

    private struct Row {
        let name: String
        let evidenceOffsets: [Int]
        let matches: [(offset: Int, timeMs: Int, confidence: Double)]
        var strongSourceIdentity = true
        let expectedClass: AnchorResolutionEvidenceClass
        let expectedVersion: String
        let expectedTimeMs: Int?
    }

    private func resolve(_ row: Row) -> ImportedAnchorResolution {
        let query = PodcastPortableAnchorQuery(
            packageScopedId: row.name,
            senderMediaTimeMs: 60_000,
            evidence: row.evidenceOffsets.enumerated().map { index, offset in
                .init(id: "sig-\(index)", signatureData: Data(), anchorOffsetMs: offset)
            }
        )
        return PodcastAcousticAnchorResolver.resolveCandidates(
            row.matches.map { (timeMs: $0.timeMs, confidence: $0.confidence) },
            query: query,
            senderDurationMs: 100_000,
            recipientDurationMs: 110_000,
            strongSourceIdentity: row.strongSourceIdentity,
            exactDigestContradiction: false,
            matchedAnchorOffsets: row.matches.map(\.offset)
        )
    }

    func testOneMatchedFlankTakesThePartialPathWhateverTheNumberOfVariants() {
        let pre = Self.pre, post = Self.post
        let two = [pre, post]
        let three = [pre, pre, post]
        let four = [pre, pre, post, post]
        let partial = "podcast-anchor-partial-flank.v2"
        let v1 = "podcast-anchor.v1"
        let rows: [Row] = [
            // One signature.
            Row(name: "1 sig, matched", evidenceOffsets: [pre], matches: [(pre, 71_000, 0.95)],
                expectedClass: .acousticVerified, expectedVersion: v1, expectedTimeMs: 71_000),
            Row(name: "1 sig, neither", evidenceOffsets: [pre], matches: [],
                expectedClass: .unresolved, expectedVersion: v1, expectedTimeMs: nil),
            // Two signatures, one per flank (the shipped partial-flank case).
            Row(name: "2 sigs, before only", evidenceOffsets: two, matches: [(pre, 71_000, 0.95)],
                expectedClass: .acousticVerified, expectedVersion: partial, expectedTimeMs: 71_000),
            Row(name: "2 sigs, after only", evidenceOffsets: two, matches: [(post, 71_000, 0.95)],
                expectedClass: .acousticVerified, expectedVersion: partial, expectedTimeMs: 71_000),
            Row(name: "2 sigs, both", evidenceOffsets: two, matches: [(pre, 71_000, 0.95), (post, 71_040, 0.94)],
                expectedClass: .fused, expectedVersion: v1, expectedTimeMs: 71_040),
            Row(name: "2 sigs, neither", evidenceOffsets: two, matches: [],
                expectedClass: .unresolved, expectedVersion: v1, expectedTimeMs: nil),
            // Three signatures: two variants before, one after.
            Row(name: "3 sigs, before only (both variants)", evidenceOffsets: three,
                matches: [(pre, 71_000, 0.95), (pre, 71_040, 0.94)],
                expectedClass: .acousticVerified, expectedVersion: partial, expectedTimeMs: 71_000),
            Row(name: "3 sigs, after only", evidenceOffsets: three, matches: [(post, 71_000, 0.95)],
                expectedClass: .acousticVerified, expectedVersion: partial, expectedTimeMs: 71_000),
            Row(name: "3 sigs, both", evidenceOffsets: three, matches: [(pre, 71_000, 0.95), (post, 71_040, 0.94)],
                expectedClass: .fused, expectedVersion: v1, expectedTimeMs: 71_040),
            // Four signatures: the playback pair and the source-window pair (#871).
            Row(name: "4 sigs, before only (both variants)", evidenceOffsets: four,
                matches: [(pre, 71_000, 0.95), (pre, 71_040, 0.94)],
                expectedClass: .acousticVerified, expectedVersion: partial, expectedTimeMs: 71_000),
            Row(name: "4 sigs, before only (one variant)", evidenceOffsets: four, matches: [(pre, 71_000, 0.95)],
                expectedClass: .acousticVerified, expectedVersion: partial, expectedTimeMs: 71_000),
            Row(name: "4 sigs, after only (both variants)", evidenceOffsets: four,
                matches: [(post, 71_000, 0.93), (post, 71_020, 0.96)],
                expectedClass: .acousticVerified, expectedVersion: partial, expectedTimeMs: 71_020),
            Row(name: "4 sigs, after only (one variant)", evidenceOffsets: four, matches: [(post, 71_000, 0.95)],
                expectedClass: .acousticVerified, expectedVersion: partial, expectedTimeMs: 71_000),
            Row(name: "4 sigs, both flanks", evidenceOffsets: four,
                matches: [(pre, 71_000, 0.95), (post, 71_040, 0.94)],
                expectedClass: .fused, expectedVersion: v1, expectedTimeMs: 71_040),
            Row(name: "4 sigs, neither", evidenceOffsets: four, matches: [],
                expectedClass: .unresolved, expectedVersion: v1, expectedTimeMs: nil),
            // Duplicate signatures that match the same moment.
            Row(name: "4 identical sigs, two match the same moment", evidenceOffsets: [pre, pre, pre, pre],
                matches: [(pre, 71_000, 0.95), (pre, 71_000, 0.95)],
                expectedClass: .acousticVerified, expectedVersion: partial, expectedTimeMs: 71_000),
            // Guards that must keep declining.
            Row(name: "4 sigs, before variants disagree on the moment", evidenceOffsets: four,
                matches: [(pre, 71_000, 0.95), (pre, 75_000, 0.94)],
                expectedClass: .ambiguous, expectedVersion: v1, expectedTimeMs: 71_000),
            Row(name: "4 sigs, before only, one variant weak", evidenceOffsets: four,
                matches: [(pre, 71_000, 0.95), (pre, 71_040, 0.72)],
                expectedClass: .ambiguous, expectedVersion: v1, expectedTimeMs: 71_000),
            Row(name: "4 sigs, before only, weak", evidenceOffsets: four, matches: [(pre, 71_000, 0.72)],
                expectedClass: .ambiguous, expectedVersion: v1, expectedTimeMs: 71_000),
            Row(name: "4 sigs, before only, weak source identity", evidenceOffsets: four,
                matches: [(pre, 71_000, 0.95)], strongSourceIdentity: false,
                expectedClass: .ambiguous, expectedVersion: v1, expectedTimeMs: 71_000),
            Row(name: "2 sigs, before only, weak source identity", evidenceOffsets: two,
                matches: [(pre, 71_000, 0.95)], strongSourceIdentity: false,
                expectedClass: .ambiguous, expectedVersion: v1, expectedTimeMs: 71_000),
            Row(name: "4 sigs, both flanks but one weak", evidenceOffsets: four,
                matches: [(pre, 71_000, 0.95), (post, 71_040, 0.72)],
                expectedClass: .ambiguous, expectedVersion: v1, expectedTimeMs: 71_000),
            Row(name: "4 sigs, both flanks disagree on the moment", evidenceOffsets: four,
                matches: [(pre, 71_000, 0.95), (post, 80_000, 0.95)],
                expectedClass: .ambiguous, expectedVersion: v1, expectedTimeMs: nil),
        ]
        for row in rows {
            let result = resolve(row)
            XCTAssertEqual(result.evidenceClass, row.expectedClass, row.name)
            XCTAssertEqual(result.algorithmVersion, row.expectedVersion, row.name)
            XCTAssertEqual(result.localMediaTimeMs, row.expectedTimeMs, row.name)
            XCTAssertEqual(result.isAmbiguous, row.expectedClass == .ambiguous, row.name)
        }
    }

    /// The partial result of a four-signature Margin goes through the same neighbour check as a
    /// two-signature one: placed between agreeing neighbours, left unresolved without them.
    func testFourSignaturePartialFlankStillNeedsNeighbourCorroboration() {
        let pre = Self.pre, post = Self.post
        let four = [pre, pre, post, post]
        let partial = resolve(Row(
            name: "m", evidenceOffsets: four, matches: [(pre, 71_000, 0.95)],
            expectedClass: .acousticVerified, expectedVersion: "", expectedTimeMs: nil
        ))
        let queries = [
            PodcastPortableAnchorQuery(packageScopedId: "lower", senderMediaTimeMs: 30_000, evidence: []),
            PodcastPortableAnchorQuery(packageScopedId: "m", senderMediaTimeMs: 60_000, evidence: []),
            PodcastPortableAnchorQuery(packageScopedId: "upper", senderMediaTimeMs: 90_000, evidence: []),
        ]
        let direct = { (time: Int) in
            ImportedAnchorResolution(
                evidenceClass: .fused, localMediaTimeMs: time, confidence: 0.95, algorithmVersion: "podcast-anchor.v1"
            )
        }
        let agreeing = PodcastAcousticAnchorResolver.corroboratePartialFlanks(
            queries: queries,
            resolutions: ["lower": direct(41_000), "m": partial, "upper": direct(101_000)]
        )
        XCTAssertEqual(agreeing["m"]?.evidenceClass, .acousticVerified)
        XCTAssertEqual(agreeing["m"]?.localMediaTimeMs, 71_000)
        XCTAssertEqual(agreeing["m"]?.algorithmVersion, "podcast-anchor-partial-flank-neighbor-corroborated.v3")

        let alone = PodcastAcousticAnchorResolver.corroboratePartialFlanks(
            queries: queries,
            resolutions: ["m": partial]
        )
        XCTAssertEqual(alone["m"]?.evidenceClass, .unresolved)
        XCTAssertNil(alone["m"]?.localMediaTimeMs)

        let offsetMoved = PodcastAcousticAnchorResolver.corroboratePartialFlanks(
            queries: queries,
            resolutions: ["lower": direct(41_000), "m": partial, "upper": direct(130_000)]
        )
        XCTAssertEqual(offsetMoved["m"]?.evidenceClass, .unresolved)
    }
}
