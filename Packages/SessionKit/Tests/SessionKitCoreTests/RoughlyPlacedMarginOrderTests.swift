import Foundation
import SessionKit
import XCTest

/// A friend's podcast Margin the placement pass couldn't place plays at the sender's own time ("Placed roughly here"),
/// so the Margins list, "Start with unheard Margins" and Next Margin put it at that time too (#5705). The shape is the
/// sharing kit's `kit-1-episode-a` packet as the Test Desk saw it on PR #5680: Ada's 0:30 Margin left unplaced by the
/// sound match (it sent sound evidence, so the pass does not promote it to a clock-only place), 2:00 and 4:30 matched
/// by sound, and 7:00 written.
final class RoughlyPlacedMarginOrderTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_791_000_000)

    func testARoughMarginAtThirtySecondsIsWhereUnheardMarginsStart() {
        let rows = rows(firstResolution: ImportedAnchorResolution(evidenceClass: .unresolved, algorithmVersion: "podcast-anchor.v1"))
        XCTAssertEqual(rows.map(\.id), ["imported-a1", "imported-a2", "imported-a3", "imported-a4"], "the list order follows where each Margin plays")
        XCTAssertEqual(rows.first?.timeMs, 30_000)
        XCTAssertEqual(MarginsArrivalPreview.startWithUnheard(rows) { _ in true }?.id, "imported-a1")
        XCTAssertEqual(MarginsControlCenter.startWithUnheardMs(rows), 30_000 - MarginsControlCenter.leadInMs)
        let next = NextMarginSkip.next(playheadMs: 0, rows: rows, autoplay: .unheard)
        XCTAssertEqual(next?.marginTimeMs, 30_000)
        XCTAssertEqual(next?.firstToPlay, .imported("a1"))
    }

    /// The same for a place the pass found twice: it plays at the sender's time as well.
    func testAMarginFoundTwiceAlsoSitsAtTheSendersTime() {
        let rows = rows(firstResolution: ImportedAnchorResolution(
            evidenceClass: .ambiguous, localMediaTimeMs: 300_000, isAmbiguous: true, algorithmVersion: "podcast-anchor.v1"))
        XCTAssertEqual(rows.map(\.id), ["imported-a1", "imported-a2", "imported-a3", "imported-a4"])
        XCTAssertEqual(MarginsArrivalPreview.startWithUnheard(rows) { _ in true }?.id, "imported-a1")
    }

    /// What doesn't play at a time keeps no time and goes last: no sender time, or a passage missing from this copy (both
    /// play after the others). An article's unplaced Margin is not offered at all, so it doesn't count.
    func testMarginsWithNoPlayingTimeStillGoLast() {
        let noSenderTime = rows(firstResolution: ImportedAnchorResolution(evidenceClass: .unresolved), firstSenderMs: nil)
        XCTAssertEqual(noSenderTime.map(\.id), ["imported-a2", "imported-a3", "imported-a4", "imported-a1"])
        XCTAssertNil(noSenderTime.last?.timeMs)

        let absent = rows(firstResolution: ImportedAnchorResolution(evidenceClass: .absentFromRecipientEdition))
        XCTAssertEqual(absent.map(\.id), ["imported-a2", "imported-a3", "imported-a4", "imported-a1"], "a passage missing from this copy plays after the others")

        let article = rows(firstResolution: ImportedAnchorResolution(evidenceClass: .unresolved), itemType: .text)
        XCTAssertFalse(article.contains { $0.id == "imported-a1" }, "an article's unplaced Margin is not offered, so it doesn't count")
    }

    /// A placed Margin keeps its placed time, not the sender's: placement of exact Margins is unchanged.
    func testAPlacedMarginKeepsItsPlacedTime() {
        let rows = rows(firstResolution: ImportedAnchorResolution(
            evidenceClass: .acousticVerified, localMediaTimeMs: 150_000, algorithmVersion: "podcast-anchor.v1"))
        XCTAssertEqual(rows.map(\.id), ["imported-a2", "imported-a1", "imported-a3", "imported-a4"])
        XCTAssertEqual(rows.first { $0.id == "imported-a1" }?.timeMs, 150_000)
    }

    // MARK: - Kit shape

    private func rows(
        firstResolution: ImportedAnchorResolution, firstSenderMs: Int? = 30_000, itemType: SharedItemType = .podcast
    ) -> [MarginsControlCenter.Row] {
        var layer = ImportedCommentaryLayer(
            id: "layer-ada", itemId: "item", packageDigest: String(repeating: "a", count: 64), packageId: "kit-1",
            itemIdentity: SharedItemIdentity(itemType: itemType, canonicalURL: "https://example.com/hpr4737.mp3", title: "HPR4737"),
            displayLabel: "Ada (synthetic test)", importedAt: t0)
        layer.isEnabled = true
        let margins = [
            margin("a1", senderMs: firstSenderMs, resolution: firstResolution, offset: 0),
            margin("a2", senderMs: 120_000, resolution: placed(120_000), offset: 1),
            margin("a3", senderMs: 270_000, resolution: placed(270_000), offset: 2),
            margin("a4", senderMs: 420_000, resolution: placed(420_000), offset: 3),
        ]
        let all = MarginsControlCenter.rows(itemId: "item", localMargins: [], layers: [layer], importedMargins: margins)
        return MarginsControlCenter.countedRows(all, layers: [layer], importedMargins: margins)
    }

    private func placed(_ ms: Int) -> ImportedAnchorResolution {
        ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: ms, algorithmVersion: "podcast-anchor.v1")
    }

    private func margin(
        _ id: String, senderMs: Int?, resolution: ImportedAnchorResolution, offset: TimeInterval
    ) -> ImportedCommentaryInterjection {
        ImportedCommentaryInterjection(
            id: id, layerId: "layer-ada", packageScopedId: id, createdAt: t0.addingTimeInterval(offset),
            anchorEvidence: PortableAnchorEvidence(
                anchorType: .media, mediaTimeMs: senderMs, machineEvidenceAssetIds: ["anchor-synthetic-\(id)-pre", "anchor-synthetic-\(id)-post"]),
            approvedTranscript: "Margin \(id).", resolution: resolution)
    }
}
