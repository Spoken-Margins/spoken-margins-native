import XCTest
@testable import SessionKit

/// Every Margin a friend sent that the listener hasn't heard, playable or not (#5400): what the item screen's intro and
/// the opened notice both read.
final class FriendUnheardMarginsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 0)

    private func layer(_ id: String = "l1", name: String? = "Ana", enabled: Bool = true) -> ImportedCommentaryLayer {
        ImportedCommentaryLayer(
            id: id, itemId: "item", packageDigest: "digest-\(id)", packageId: "p",
            itemIdentity: SharedItemIdentity(itemType: .text, title: "Article"),
            displayLabel: name, importedAt: now, sourceResolutionStatus: .resolved, isEnabled: enabled)
    }

    private func record(_ id: String, layer: String = "l1", placedAt char: Int? = nil, replyTo parent: MarginPacketIdentity? = nil)
        -> ImportedCommentaryInterjection {
        ImportedCommentaryInterjection(
            id: id, layerId: layer, packageScopedId: "packet-\(id)", createdAt: now,
            anchorEvidence: PortableAnchorEvidence(anchorType: .text), approvedTranscript: "A written Margin",
            resolution: char.map { ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: $0, confidence: 1) }
                ?? ImportedAnchorResolution(evidenceClass: .unresolved),
            replyLinks: parent.map { [MarginReplyLink(conversationId: "c", parentPackageDigest: $0.packageDigest, parentPackageScopedId: $0.packageScopedId)] })
    }

    private func own(sharedAs identity: MarginPacketIdentity) -> Interjection {
        Interjection(
            id: "ij-001", itemId: "item", sessionId: "session", targetType: .item, targetId: "item", createdAt: now, roughPercent: 0,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 10, anchorBefore: "", anchorAfter: ""),
            audioPath: "ij-001.m4a", audioStatus: "ready", transcriptionStatus: "complete", transcript: "Words", cleanedTranscript: nil,
            displayText: "Words", status: "active", sharedAs: [identity])
    }

    func testAnUnplacedMarginCountsAndAHeardOneDoesNot() {
        var heard = record("heard")
        heard.firstHeardAt = now
        let waiting = FriendUnheardMargins.waiting(layers: [layer()], records: ["l1": [record("unplaced"), heard]])
        XCTAssertEqual(waiting.map(\.interjection.id), ["unplaced"])
        XCTAssertEqual(waiting.first?.waitingMargin.senderName, "Ana")
        XCTAssertTrue(SharedMarginReview.entries(layers: [layer()], records: ["l1": [record("unplaced")]]).isEmpty,
                      "the review can't play it, which is why this list exists")
    }

    func testTheListenersOwnEchoDoesNotCount() {
        let echo = record("echo")
        let mine = own(sharedAs: MarginPacketIdentity(packageDigest: "digest-l1", packageScopedId: echo.packageScopedId))
        XCTAssertTrue(FriendUnheardMargins.waiting(layers: [layer()], records: ["l1": [echo]], ownMargins: [mine]).isEmpty)
    }

    func testAReplyToTheListenerCarriesItsParent() {
        let identity = MarginPacketIdentity(packageDigest: "mine", packageScopedId: "mine-1")
        let mine = own(sharedAs: identity)
        let waiting = FriendUnheardMargins.waiting(layers: [layer()], records: ["l1": [record("r", replyTo: identity)]], ownMargins: [mine])
        XCTAssertEqual(waiting.first?.waitingMargin.replyToYouParentId, mine.sessionScopedId)
    }

    /// The intro's "can't play" list: what the review didn't keep, on layers the listener still has on.
    func testNotPlayableLeavesOutWhatPlaysAndLayersSwitchedOffOrForAnotherCopy() {
        var otherCopy = layer("l3", name: "Cy")
        otherCopy.sourceResolutionStatus = .wrongSource
        let layers = [layer("l1"), layer("l2", name: "Ben", enabled: false), otherCopy]
        let records = ["l1": [record("placed", placedAt: 10), record("unplaced")], "l2": [record("off", layer: "l2")],
                       "l3": [record("elsewhere", layer: "l3")]]
        let entries = SharedMarginReview.entries(layers: layers, records: records)
        XCTAssertEqual(entries.map(\.interjection.id), ["placed"])
        let waiting = FriendUnheardMargins.waiting(layers: layers, records: records)
        XCTAssertEqual(waiting.map(\.interjection.id), ["placed", "unplaced", "off", "elsewhere"], "the opened notice counts them all")
        XCTAssertEqual(FriendUnheardMargins.notPlayable(waiting, besides: entries).map(\.interjection.id), ["unplaced"])

        let intro = FriendMarginsIntro(entries: entries, unheard: waiting, noun: .article)
        XCTAssertEqual(intro?.countLine, "1 Margin · about 1 min")
        XCTAssertEqual(intro?.notPlayableLine, "1 more can't play at its place. It's listed below.")
        XCTAssertEqual(intro?.explanation, "A Margin is a note Ana left at a moment in this article.")
    }

    /// A deleted layer gives nothing, and a heard Margin beside a playable one is in neither list.
    func testNotPlayableLeavesOutADeletedLayerAndAHeardMargin() {
        var deleted = layer("l2", name: "Ben")
        deleted.deletedAt = now
        var heard = record("heard")
        heard.firstHeardAt = now
        let layers = [layer("l1"), deleted]
        let records = ["l1": [record("placed", placedAt: 10), heard], "l2": [record("gone", layer: "l2")]]
        let entries = SharedMarginReview.entries(layers: layers, records: records)
        XCTAssertEqual(entries.map(\.interjection.id), ["placed"])
        let waiting = FriendUnheardMargins.waiting(layers: layers, records: records)
        XCTAssertFalse(waiting.map(\.interjection.id).contains("heard"))
        XCTAssertTrue(FriendUnheardMargins.notPlayable(waiting, besides: entries).isEmpty)
        XCTAssertNil(FriendMarginsIntro(entries: entries, unheard: waiting, noun: .article)?.notPlayableLine)
    }
}
