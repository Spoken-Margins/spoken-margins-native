import Foundation
import XCTest
@testable import SessionKit

/// A friend's Margin has one position in the session the listener is in (#6459): on the listener's own narration, a
/// Margin matched in their text sits where that passage is heard, for Skim, Now, the Margins lists and review order.
final class SharedMarginSessionPlaceTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    /// The listener's narration: characters 0..<100 in the first 10 s, 100..<1000 over the next 90 s.
    private let timeline = TranscriptTimeline(segments: [
        MediaTimelineSegment(id: "s1", startMs: 0, endMs: 10_000, startChar: 0, endChar: 100, text: "one"),
        MediaTimelineSegment(id: "s2", startMs: 10_000, endMs: 100_000, startChar: 100, endChar: 1_000, text: "two"),
    ], chapters: [])
    private var narration: SharedMarginClock { .narration(SharedMarginNarrationMap(timeline: timeline)) }

    private func margin(
        _ id: String, senderMs: Int? = nil, senderChar: Int? = nil, resolution: ImportedAnchorResolution, layer: String = "layer"
    ) -> ImportedCommentaryInterjection {
        ImportedCommentaryInterjection(
            id: id, layerId: layer, packageScopedId: id, createdAt: t0,
            anchorEvidence: PortableAnchorEvidence(anchorType: senderMs == nil ? .text : .media, startChar: senderChar, mediaTimeMs: senderMs),
            approvedTranscript: "words \(id)", audioPath: "\(id).m4a", resolution: resolution)
    }

    private func verified(_ char: Int) -> ImportedAnchorResolution {
        ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: char)
    }

    private func articleLayer(_ itemType: SharedItemType = .text) -> ImportedCommentaryLayer {
        var layer = ImportedCommentaryLayer(
            id: "layer", itemId: "item", packageDigest: String(repeating: "a", count: 64), packageId: "p",
            itemIdentity: SharedItemIdentity(itemType: itemType, title: "Article"), displayLabel: "Sam", importedAt: t0)
        layer.isEnabled = true
        return layer
    }

    /// A sender on the on-device voice: only text, matched at 500 (50 s on the listener's narration).
    private var onDevice: ImportedCommentaryInterjection { margin("onDevice", senderChar: 480, resolution: verified(500)) }
    /// A sender on their own narration: 200 s on another voice's clock, matched at 100 (10 s here).
    private var narrated: ImportedCommentaryInterjection {
        margin("narrated", senderMs: 200_000, senderChar: 95, resolution: verified(100))
    }
    /// Matched at 900 (90 s), but the sender's narration said 5 s.
    private var lateMatch: ImportedCommentaryInterjection {
        margin("lateMatch", senderMs: 5_000, senderChar: 880, resolution: verified(900))
    }

    // MARK: The rule

    func testOneRulePerClock() {
        struct Row {
            let name: String
            let margin: ImportedCommentaryInterjection
            let clock: SharedMarginClock
            let expected: SharedMarginSessionPlace?
        }
        let unverified = ImportedAnchorResolution(evidenceClass: .mapInterpolated, localStartChar: 300)
        let ambiguous = ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: 300, isAmbiguous: true)
        let absent = ImportedAnchorResolution(evidenceClass: .absentFromRecipientEdition)
        let unresolved = ImportedAnchorResolution(evidenceClass: .unresolved)
        let podcast = ImportedAnchorResolution(evidenceClass: .transcriptVerified, localMediaTimeMs: 42_000)
        let rows: [Row] = [
            // Narration: the matched passage on the narration's clock, never the sender's other clock.
            Row(name: "narration, verified text", margin: onDevice, clock: narration, expected: .init(position: 50_000, isApproximate: false)),
            Row(name: "narration, verified text over sender time", margin: narrated, clock: narration,
                expected: .init(position: 10_000, isApproximate: false)),
            Row(name: "narration, unverified text", margin: margin("u", resolution: unverified), clock: narration,
                expected: .init(position: 30_000, isApproximate: true)),
            Row(name: "narration, no match: sender's offset there", margin: margin("s", senderMs: 7_000, senderChar: 200, resolution: unresolved),
                clock: narration, expected: .init(position: 20_000, isApproximate: true)),
            Row(name: "narration, only a sender time", margin: margin("t", senderMs: 7_000, resolution: unresolved), clock: narration,
                expected: .init(position: 7_000, isApproximate: true)),
            Row(name: "narration, passage past the render", margin: margin("p", senderMs: 7_000, resolution: verified(5_000)),
                clock: narration, expected: nil),
            Row(name: "narration, found twice", margin: margin("a", senderMs: 7_000, senderChar: 200, resolution: ambiguous),
                clock: narration, expected: nil),
            Row(name: "narration, missing from this edition", margin: margin("m", senderMs: 7_000, senderChar: 200, resolution: absent),
                clock: narration, expected: nil),
            // Text: offsets, never a time.
            Row(name: "text, verified", margin: narrated, clock: .text, expected: .init(position: 100, isApproximate: false)),
            Row(name: "text, unverified", margin: margin("u", resolution: unverified), clock: .text, expected: .init(position: 300, isApproximate: true)),
            Row(name: "text, no match: no stop at the sender's offset", margin: margin("s", senderMs: 7_000, senderChar: 200, resolution: unresolved),
                clock: .text, expected: nil),
            Row(name: "text, only a sender time", margin: margin("t", senderMs: 7_000, resolution: unresolved), clock: .text, expected: nil),
            // Media: a podcast's time, as `SharedMarginPlaybackPosition` has it.
            Row(name: "media, placed", margin: margin("pod", senderMs: 40_000, resolution: podcast), clock: .media,
                expected: .init(position: 42_000, isApproximate: false)),
            Row(name: "media, sender time", margin: margin("pod", senderMs: 40_000, resolution: unresolved), clock: .media,
                expected: .init(position: 40_000, isApproximate: true)),
        ]
        for row in rows {
            XCTAssertEqual(SharedMarginSessionPlace(row.margin, clock: row.clock), row.expected, row.name)
        }
    }

    func testThePublisherMapIsTheOneSeekTextUses() {
        let publisherLike = SharedMarginNarrationMap { $0 == 500 ? 123_000 : nil }
        XCTAssertEqual(SharedMarginSessionPlace(onDevice, clock: .narration(publisherLike))?.position, 123_000)
    }

    func testATapPlaysTheMomentWhereTheStopIs() {
        // On narration the moment plays at the passage, not the sender's other clock.
        XCTAssertEqual(SharedMarginMomentPlace.position(narrated, sessionClock: narration), .init(mediaTimeMs: 10_000, isApproximate: false))
        XCTAssertEqual(SharedMarginMomentPlace.position(onDevice, sessionClock: narration), .init(mediaTimeMs: 50_000, isApproximate: false))
        // Elsewhere, as before.
        XCTAssertEqual(SharedMarginMomentPlace.position(narrated, sessionClock: .media), SharedMarginPlaybackPosition(narrated))
        XCTAssertEqual(SharedMarginMomentPlace.position(narrated, sessionClock: nil), SharedMarginPlaybackPosition(narrated))
    }

    // MARK: The four readers on the listener's narration

    func testSkimStopsAtThePassageOnNarration() {
        let stops = SkimStopRouting.stops(
            textChapters: [], mediaChapters: [], ownMargins: [], sharedMargins: [onDevice, narrated],
            unit: .milliseconds, sharedClock: narration)
        XCTAssertEqual(stops.stops.filter { $0.kind == .margin }.map(\.id), ["narrated", "onDevice"])
        XCTAssertEqual(stops.stops.filter { $0.kind == .margin }.map(\.position), [10_000, 50_000])
        // A podcast stays on its own clock.
        XCTAssertEqual(SkimStop.margin(margin("pod", senderMs: 40_000, resolution: .init(evidenceClass: .unresolved)), unit: .milliseconds)?.position, 40_000)
        // A text session keeps offsets.
        XCTAssertEqual(SkimStop.margin(onDevice, unit: .characters(perSecond: 15))?.position, 500)
    }

    func testNowCountsDownToThePassageOnNarration() {
        let layer = articleLayer()
        let now = [onDevice, narrated].compactMap { PlaybackNowMargins.Margin(shared: $0, layer: layer, itemID: "item", clock: narration) }
        XCTAssertEqual(now.map(\.position), [50, 10])
        XCTAssertEqual(now.map(\.isApproximate), [false, false])
        // A text clock has no seconds to count down.
        XCTAssertNil(PlaybackNowMargins.Margin(shared: onDevice, layer: layer, itemID: "item", clock: .text))
    }

    func testMarginsTabThreadsAFriendsTextMarginAmongTheListenersOwnOnNarration() {
        var anchor = Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "")
        anchor.mediaTimeMs = 30_000
        let own = Interjection(
            id: "mine", itemId: "item", sessionId: "session", targetType: .item, targetId: "item", createdAt: t0, roughPercent: 0,
            anchor: anchor, audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "Mine",
            cleanedTranscript: nil, displayText: "Mine", status: "active", captureKind: .written)
        let rows = MarginsControlCenter.rows(
            itemId: "item", localMargins: [own], layers: [articleLayer()], importedMargins: [onDevice, narrated],
            sharedClock: narration)
        XCTAssertEqual(rows.map(\.reference), [.imported("narrated"), .local("session::mine"), .imported("onDevice")])
        XCTAssertEqual(rows.map(\.timeMs), [10_000, 30_000, 50_000])

        // The live list's rows (`PlaybackMarginsList`) agree.
        let entries = MarginCollection.Entries(
            privateRows: [MarginCollection.PrivateEntry(interjection: own, itemTitle: "Article", sessionDate: nil)],
            sharedRows: [onDevice, narrated].map { MarginCollection.SharedEntry(interjection: $0, layer: articleLayer(), itemTitle: "Article") })
        let list = PlaybackMarginsList.rows(itemID: "item", entries: entries, filter: .all, sharedClock: narration)
        XCTAssertEqual(list.map(\.position), [.mediaTimeMs(10_000), .mediaTimeMs(30_000), .mediaTimeMs(50_000)])
    }

    func testReviewOrderFollowsTheTextNotTheSendersNarrationTime() {
        let entries = [lateMatch, onDevice, narrated].map {
            MarginCollection.SharedEntry(interjection: $0, layer: articleLayer(), itemTitle: "Article")
        }
        let groups = SharedMarginGroups.groups(from: entries, libraryItemIDs: ["item"])
        XCTAssertEqual(groups.first?.entries.map(\.interjection.id), ["narrated", "onDevice", "lateMatch"])
    }
}
