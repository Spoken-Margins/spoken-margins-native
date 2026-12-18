import Foundation
import XCTest
@testable import SessionKit

/// Where a reply to a shared Margin sends the source before recording (#473). The audit of #1570 found that an
/// article or PDF Margin, anchored to text, had no place at all, so Reply never showed.
final class SharedMarginReplyPlaceTests: XCTestCase {
    private func margin(senderMs: Int? = nil, _ resolution: ImportedAnchorResolution) -> ImportedCommentaryInterjection {
        ImportedCommentaryInterjection(
            id: "imported-1", layerId: "layer-1", packageScopedId: "pkg::ij-002",
            createdAt: Date(timeIntervalSince1970: 1_790_000_000),
            anchorEvidence: PortableAnchorEvidence(anchorType: senderMs == nil ? .text : .media, mediaTimeMs: senderMs),
            approvedTranscript: "A thought.", resolution: resolution
        )
    }

    func testAnArticleMarginMatchedInTheListenersTextRepliesAtThatPassage() {
        let place = SharedMarginReplyPlace(margin(.init(evidenceClass: .articleTextVerified, localStartChar: 1_200, localEndChar: 1_260)))
        XCTAssertEqual(place, .text(charOffset: 1_200))
    }

    func testAPassageAtTheStartOfTheTextIsAPlace() {
        XCTAssertEqual(SharedMarginReplyPlace(margin(.init(evidenceClass: .articleTextVerified, localStartChar: 0))), .text(charOffset: 0))
    }

    func testAPodcastMarginKeepsItsTimeAndAMediaTimeWinsOverText() {
        XCTAssertEqual(SharedMarginReplyPlace(margin(.init(evidenceClass: .exactEdition, localMediaTimeMs: 33_000))), .media(timeMs: 33_000))
        let both = ImportedAnchorResolution(evidenceClass: .exactEdition, localStartChar: 40, localMediaTimeMs: 5_000)
        XCTAssertEqual(SharedMarginReplyPlace(margin(both)), .media(timeMs: 5_000))
    }

    func testAnUnmatchedPodcastMarginStillFallsBackToTheSendersTime() {
        XCTAssertEqual(SharedMarginReplyPlace(margin(senderMs: 302_926, .init(evidenceClass: .unresolved))), .media(timeMs: 302_926))
    }

    /// An article the sender heard as prepared narration sends that narration's time beside its text (#6425). A match in
    /// the listener's text wins; the sender's time is kept only when the text gave no single place.
    func testASendersNarrationTimeNeverBeatsAPassageMatchedInTheListenersText() {
        let matched = ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: 1_200, localEndChar: 1_260)
        XCTAssertEqual(SharedMarginReplyPlace(margin(senderMs: 95_000, matched)), .text(charOffset: 1_200))
        XCTAssertEqual(SharedMarginListPlay(margin(senderMs: 95_000, matched)), .textPassage)
        // The time readers (Now, Skim, the playback list, review order, a moment on another item) keep the sender's
        // time, marked approximate, as before: they have no way yet to find a passage on the listener's own clock.
        XCTAssertEqual(SharedMarginPlaybackPosition(margin(senderMs: 95_000, matched)), .init(mediaTimeMs: 95_000, isApproximate: true))
        XCTAssertEqual(SharedMarginReplyPlace(margin(senderMs: 95_000, .init(evidenceClass: .articleTextVerified, localStartChar: 0))),
                       .text(charOffset: 0))
        let noSinglePlace: [ImportedAnchorResolution] = [
            .init(evidenceClass: .articleTextVerified, localStartChar: 300, isAmbiguous: true),
            .init(evidenceClass: .articleTextVerified),
            .init(evidenceClass: .articleTextVerified, localStartChar: -1),
            .init(evidenceClass: .ambiguous, localStartChar: 300, isAmbiguous: true),
            .init(evidenceClass: .unresolved),
        ]
        for resolution in noSinglePlace {
            XCTAssertEqual(SharedMarginReplyPlace(margin(senderMs: 95_000, resolution)), .media(timeMs: 95_000),
                           "\(resolution.evidenceClass) \(String(describing: resolution.localStartChar))")
        }
    }

    /// A tap that plays a friend's moment (Timeline, Now, Skim, Reactions, a reply's parent) takes a text-matched Margin to
    /// its passage when its item is open, and starts the moment player otherwise (#6425, review of #6429).
    func testAMomentTapOnTheOpenItemGoesToAMatchedPassage() {
        let matched = ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: 1_200, localEndChar: 1_260)
        let rows: [(String, ImportedCommentaryInterjection, String?, String, Bool)] = [
            ("matched, sender time, item open", margin(senderMs: 95_000, matched), "item-1", "item-1", true),
            ("matched, no sender time, item open", margin(matched), "item-1", "item-1", true),
            ("matched, another item open", margin(senderMs: 95_000, matched), "item-1", "item-2", false),
            ("matched, nothing open", margin(senderMs: 95_000, matched), "item-1", "", false),
            ("matched, layer has no item", margin(senderMs: 95_000, matched), nil, "", false),
            ("ambiguous text, sender time", margin(senderMs: 95_000, .init(evidenceClass: .articleTextVerified, localStartChar: 3, isAmbiguous: true)), "item-1", "item-1", false),
            ("podcast match", margin(.init(evidenceClass: .exactEdition, localMediaTimeMs: 33_000)), "item-1", "item-1", false),
            ("unmatched, sender time", margin(senderMs: 302_926, .init(evidenceClass: .unresolved)), "item-1", "item-1", false),
        ]
        for (label, interjection, layerItem, openItem, expected) in rows {
            XCTAssertEqual(SharedMarginListPlay.playsAtPassage(interjection, layerItemId: layerItem, openItemId: openItem), expected, label)
        }
    }

    func testNoPlaceWhenTheTextWasNotMatchedOrIsAmbiguous() {
        let neighbours: [ImportedAnchorResolution] = [
            .init(evidenceClass: .articleTextVerified),
            .init(evidenceClass: .articleTextVerified, localStartChar: -1),
            .init(evidenceClass: .articleTextVerified, localStartChar: 300, isAmbiguous: true),
            .init(evidenceClass: .unresolved, localStartChar: 300),
            .init(evidenceClass: .absentFromRecipientEdition, localStartChar: 300),
            .init(evidenceClass: .ambiguous, localStartChar: 300, isAmbiguous: true),
        ]
        for resolution in neighbours {
            XCTAssertNil(SharedMarginReplyPlace(margin(resolution)), "\(resolution.evidenceClass) \(String(describing: resolution.localStartChar))")
        }
    }
}
