import XCTest
@testable import SessionKit

/// #5701: the owner's phone, 2026-12-02. A web packet (clock time only) with one Margin at 13:49 on an episode 13:49.6
/// long, imported onto an item marked complete whose saved place is 13:41. The item screen showed only "Continue".
/// This walks the shared rules the screen uses, from the imported records to the button, with the same numbers.
final class FriendMarginOnFinishedItemTests: XCTestCase {
    private let durationMs = 829_640
    private let placeMs = 821_638
    private let marginMs = 829_000

    private func layer(status: ImportedSourceResolutionStatus) -> ImportedCommentaryLayer {
        ImportedCommentaryLayer(
            id: "layer", itemId: "item", packageDigest: "d", packageId: "p",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode"), displayLabel: "Shanti",
            importedAt: Date(timeIntervalSince1970: 0), sourceResolutionStatus: status, isEnabled: true)
    }

    private func record(resolution: ImportedAnchorResolution, heardAt: Date? = nil) -> ImportedCommentaryInterjection {
        ImportedCommentaryInterjection(
            id: "m1", layerId: "layer", packageScopedId: "packet-m1", createdAt: Date(timeIntervalSince1970: 0),
            anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: marginMs),
            approvedTranscript: "Voice Margin at 13:49 in “Episode”, recorded 1 Dec 2026",
            audioPath: "imported/layer/m1.m4a", audioDurationMs: 80_000, resolution: resolution, firstHeardAt: heardAt)
    }

    private var session: Session {
        Session(
            id: "s", itemId: "item", updatedAt: Date(timeIntervalSince1970: 1), status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: "item",
            position: Position(charOffset: 0, mediaTimeMs: placeMs), completionPercent: 98, playbackRate: 1)
    }

    private func choices(
        status: ImportedSourceResolutionStatus, resolution: ImportedAnchorResolution, heardAt: Date? = nil
    ) -> (Int, ItemListeningChoices) {
        let entries = SharedMarginReview.entriesInMemory(
            layers: [layer(status: status)], records: ["layer": [record(resolution: resolution, heardAt: heardAt)]], durationMs: durationMs)
        let behind = PlayRule.itemScreenMarginsBehind(
            entries, itemId: "item", sessions: [session], addedAgainAt: nil, declined: NewMarginsOfferMemory())
        let made = ItemListeningChoices(
            unheardFriendMargins: entries.map(\.waitingMargin), marginsBehindPlace: behind.map(\.waitingMargin),
            placeIsAtEnd: false, hasFinishedSession: false, hasContinuationSession: true, isPreparingAudio: false)
        return (entries.count, made)
    }

    func testTheOwnersCaseOffersTheFriendsMarginForEveryLayerState() {
        let clockOnly = ImportedAnchorResolution(
            evidenceClass: .timestampFallback, localMediaTimeMs: marginMs,
            algorithmVersion: "podcast-anchor-sender-clock.v1")
        let cases: [(String, ImportedSourceResolutionStatus, ImportedAnchorResolution)] = [
            ("placed by clock, resolved", .resolved, clockOnly),
            ("placed by clock, context only", .contextOnly, clockOnly),
            ("not placed yet, context only", .contextOnly, ImportedAnchorResolution(evidenceClass: .unresolved)),
        ]
        for (name, status, resolution) in cases {
            let (count, made) = choices(status: status, resolution: resolution)
            XCTAssertEqual(count, 1, "\(name): the Margin is on the unheard list")
            XCTAssertNotEqual(made.primaryTitle, "Continue", "\(name): not a bare Continue")
            XCTAssertNotNil(made.secondaryTitle, "\(name): a friend choice is offered")
        }
    }

    /// The one state of the Margin that gives exactly what the owner saw: it is already marked heard.
    func testAMarginAlreadyMarkedHeardGivesTheBareContinue() {
        let clockOnly = ImportedAnchorResolution(
            evidenceClass: .timestampFallback, localMediaTimeMs: marginMs, algorithmVersion: "podcast-anchor-sender-clock.v1")
        let (count, made) = choices(status: .contextOnly, resolution: clockOnly, heardAt: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(count, 0)
        XCTAssertEqual(made.primaryTitle, "Continue")
        XCTAssertNil(made.secondaryTitle)
    }
}
