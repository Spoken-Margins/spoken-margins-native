import Foundation
import XCTest
@testable import SessionKit

/// #6398: a friend's podcast Margin placed by the words on one side of it only (`one-side.v1`) is a guess. Every reader
/// that says "approximate" or "verified" reads it as one, through `ImportedAnchorResolution.isApproximatePlacement`, so
/// the listener hears it "about here" and never sees it called placed exactly.
final class OneSidedPlacementReadersTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_777_000_000)

    private var guess: ImportedAnchorResolution {
        ImportedAnchorResolution(
            evidenceClass: .transcriptVerified, localMediaTimeMs: 11_000, confidence: 0.8,
            algorithmVersion: ImportedAnchorResolution.oneSidedTranscriptAlgorithmVersion)
    }

    private var twoSided: ImportedAnchorResolution {
        ImportedAnchorResolution(
            evidenceClass: .transcriptVerified, localMediaTimeMs: 11_000, confidence: 0.9,
            algorithmVersion: "podcast-transcript-anchor.v2")
    }

    private var fused: ImportedAnchorResolution {
        ImportedAnchorResolution(
            evidenceClass: .fused, localMediaTimeMs: 11_200, confidence: 0.9, algorithmVersion: "podcast-anchor-fusion.v1")
    }

    func testTheVersionStringIsThePersistedOne() {
        XCTAssertEqual(ImportedAnchorResolution.oneSidedTranscriptAlgorithmVersion, "podcast-transcript-anchor.one-side.v1")
    }

    func testOnlyGuessesAreApproximate() {
        XCTAssertTrue(guess.isApproximatePlacement)
        XCTAssertFalse(twoSided.isApproximatePlacement)
        XCTAssertFalse(fused.isApproximatePlacement)
        XCTAssertTrue(ImportedAnchorResolution(evidenceClass: .mapInterpolated, localMediaTimeMs: 1).isApproximatePlacement)
        XCTAssertTrue(ImportedAnchorResolution(evidenceClass: .timestampFallback, localMediaTimeMs: 1).isApproximatePlacement)
        for exact in [AnchorResolutionEvidenceClass.exactEdition, .acousticVerified, .recipientConfirmed, .articleTextVerified] {
            XCTAssertFalse(ImportedAnchorResolution(evidenceClass: exact, localMediaTimeMs: 1).isApproximatePlacement, "\(exact)")
        }
        // The version string alone doesn't make a guess: it belongs to the transcript class.
        XCTAssertFalse(ImportedAnchorResolution(
            evidenceClass: .acousticVerified, localMediaTimeMs: 1,
            algorithmVersion: ImportedAnchorResolution.oneSidedTranscriptAlgorithmVersion).isApproximatePlacement)
    }

    func testTheTappedPositionIsMarkedApproximate() {
        let position = SharedMarginPlaybackPosition(margin(guess))
        XCTAssertEqual(position, SharedMarginPlaybackPosition(mediaTimeMs: 11_000, isApproximate: true))
        XCTAssertEqual(SharedMarginPlaybackPosition(margin(fused)), SharedMarginPlaybackPosition(mediaTimeMs: 11_200, isApproximate: false))
        XCTAssertEqual(SharedMarginPlaybackPosition(margin(twoSided)), SharedMarginPlaybackPosition(mediaTimeMs: 11_000, isApproximate: false))
    }

    func testThePlanPlaysItRoughlyAtItsPlace() {
        XCTAssertEqual(SharedMarginPrompts.plan(margin(guess), in: layer(), durationMs: nil), .roughly(mediaTimeMs: 11_000))
        XCTAssertEqual(SharedMarginPrompts.plan(margin(twoSided), in: layer(), durationMs: nil), .placed(mediaTimeMs: 11_000))
    }

    func testTheImportSheetSaysRoughly() {
        XCTAssertEqual(SharedMarginPlacementWording.line(for: guess), SharedMarginPlacementWording.approximate)
        XCTAssertEqual(SharedMarginPlacementWording.line(for: twoSided), SharedMarginPlacementWording.placed)
    }

    func testTheThreadParentReadsAbout() {
        let parentId = MarginPacketIdentity(packageDigest: "digest-a", packageScopedId: "a-1")
        let parent = margin(guess, id: "a1", scoped: "a-1")
        let reply = margin(.init(evidenceClass: .unresolved), id: "a2", scoped: "a-2",
                           links: [MarginReplyLink.replying(to: parentId, parentConversationId: nil)])
        let context = MarginThreadPresentation.parentContext(
            of: .imported("a2"), itemId: "item", localMargins: [], layers: [layer()], importedMargins: [parent, reply])
        XCTAssertEqual(context?.place, .clock(ms: 11_000, approximate: true))
    }

    /// A guess sits where the matched words end in this copy, not at the sender's clock: it gets the general caution,
    /// never the copy-length note, which is about the sender's clock.
    func testThePinnedCardGivesTheCautionNotTheLengthNote() {
        let target = PinnedMarginCardDetail.Target(
            interjection: margin(guess), layer: layer(), plan: SharedMarginPrompts.plan(margin(guess), in: layer(), durationMs: 314_184),
            placingDescription: nil, listenerCopyMs: 314_184, subject: .friend("Ben"))
        XCTAssertEqual(target.placementLine, SharedMarginPlacementWording.approximatePositionNote)
    }

    // MARK: Helpers

    private func layer() -> ImportedCommentaryLayer {
        var layer = ImportedCommentaryLayer(
            id: "layer", itemId: "item", packageDigest: "digest-a", packageId: "p",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode", durationMs: 347_184),
            displayLabel: "Ben", importedAt: t0, sourceResolutionStatus: .resolved, isEnabled: true)
        layer.resolvedRecipientEditionSHA256 = "digest"
        return layer
    }

    private func margin(
        _ resolution: ImportedAnchorResolution, id: String = "ij-001", scoped: String = "packet-ij-001",
        links: [MarginReplyLink]? = nil
    ) -> ImportedCommentaryInterjection {
        ImportedCommentaryInterjection(
            id: id, layerId: "layer", packageScopedId: scoped, createdAt: t0,
            anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 60_000),
            approvedTranscript: "Words", resolution: resolution, replyLinks: links)
    }
}
