import XCTest
@testable import SessionKit

/// #5818: after a listener reported a friend's club Margin, the item screen kept the friend's card with "No Margins here".
/// A card shows only while it holds a Margin, a Listening Map or stops the listener can use.
final class FriendLayerCardsTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1_777_000_000)

    private func layer(
        _ id: String, digest: String? = nil, map: Bool = false, deleted: Bool = false
    ) -> ImportedCommentaryLayer {
        ImportedCommentaryLayer(
            id: id, packageDigest: digest ?? "digest-\(id)", packageId: "package-\(id)",
            itemIdentity: SharedItemIdentity(itemType: .text, title: "Essay"), displayLabel: "Ana", importedAt: date,
            deletedAt: deleted ? date : nil,
            listeningMapProposals: map
                ? [PortableListeningMapProposalArtifact(id: "map", createdAt: date, generator: "test", scenes: [])] : nil)
    }

    private func margin(_ id: String, layer: String, resolution: ImportedAnchorResolution? = nil) -> ImportedCommentaryInterjection {
        ImportedCommentaryInterjection(
            id: id, layerId: layer, packageScopedId: id, createdAt: date,
            anchorEvidence: PortableAnchorEvidence(anchorType: .text, exactText: "quiet mornings"),
            approvedTranscript: "Words of \(id)", resolution: resolution ?? ImportedAnchorResolution(evidenceClass: .exactEdition))
    }

    private func shown(_ layers: [ImportedCommentaryLayer], _ records: [String: [ImportedCommentaryInterjection]]) -> [String] {
        FriendLayerCards.shown(layers, records: records).map(\.id)
    }

    func testACardShowsOnlyWhileItHasSomethingToHearOrManage() {
        let ana = layer("ana")
        XCTAssertEqual(shown([ana], ["ana": [margin("a1", layer: "ana")]]), ["ana"], "one Margin")
        XCTAssertEqual(shown([ana], ["ana": []]), [], "every Margin hidden: the loader leaves the key with none")
        XCTAssertEqual(
            shown([ana], ["ana": [margin("a2", layer: "ana")]]), ["ana"], "two Margins, one hidden: the other keeps the card")
        XCTAssertEqual(shown([layer("map", map: true)], ["map": []]), ["map"], "a Listening Map and no Margins")
        XCTAssertEqual(
            shown([layer("stops", digest: ImportedCommentaryLayer.stopLayerDigestPrefix(.ai) + "abc")], ["stops": []]),
            ["stops"], "a stop set keeps its own card")
        XCTAssertEqual(shown([layer("gone", deleted: true)], ["gone": [margin("g1", layer: "gone")]]), [], "deleted")
        XCTAssertEqual(shown([ana], [:]), ["ana"], "no records key: kept, as OwnMarginEchoes keeps it")
        XCTAssertEqual(
            shown([ana], ["ana": [margin("a1", layer: "ana", resolution: ImportedAnchorResolution(evidenceClass: .unresolved))]]),
            ["ana"], "a Margin still being placed is one the listener can see")
    }

    /// A report hides a layer's Margins one call at a time (`hideMargins(ofReportedLayer:)`), and each call reloads; the
    /// card stays through the calls and goes at the last.
    func testAReportEmptyingOneOfTwoLayersLeavesOnlyTheOther() {
        let ana = layer("ana")
        let ben = layer("ben")
        let anaMargins = ["a1", "a2", "a3"].map { margin($0, layer: "ana") }
        let benMargins = [margin("b1", layer: "ben")]
        for hiddenSoFar in 0..<anaMargins.count {
            XCTAssertEqual(
                shown([ana, ben], ["ana": Array(anaMargins.dropFirst(hiddenSoFar)), "ben": benMargins]), ["ana", "ben"],
                "\(hiddenSoFar) of 3 hidden")
        }
        XCTAssertEqual(shown([ana, ben], ["ana": [], "ben": benMargins]), ["ben"])
    }
    /// The audit of #6140 on fb64991: an answer through a reply box follows the same card rule, whatever its box's state.
    /// Its "Report this answer" and "Stop answers through this link" live on in the item's ⋯ menu (`ReplyAnswerMenuTests`).
    func testAReplyBoxsAnswerLosesItsCardWithItsLastVisibleMargin() {
        let answer = layer("answer")
        XCTAssertEqual(shown([answer], ["answer": []]), [], "every Margin hidden or reported")
        XCTAssertEqual(shown([answer], ["answer": [margin("m1", layer: "answer")]]), ["answer"], "a visible Margin")
    }
}
