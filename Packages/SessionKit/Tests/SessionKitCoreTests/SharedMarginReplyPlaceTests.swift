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

    private func layer(on: Bool = true, itemId: String? = "item-1") -> ImportedCommentaryLayer {
        ImportedCommentaryLayer(
            id: "layer-1", itemId: itemId, packageDigest: String(repeating: "a", count: 64), packageId: "pkg",
            itemIdentity: SharedItemIdentity(itemType: .text, title: "An article"), displayLabel: "Ana",
            importedAt: Date(timeIntervalSince1970: 1_790_000_000), sourceResolutionStatus: .resolved, isEnabled: on)
    }

    /// Every tap that plays a friend's Margin (the Margins tab, the Timeline, Now, Skim, Reactions, a reply's parent) asks
    /// one route (#6425). A text match goes to its passage, on whichever item: the passage route opens the Margin's item
    /// itself (audit on 70c2f70, finding 1). On a layer the listener turned off, the passage route can't find the Margin,
    /// so one that also has the sender's time plays its moment, as it did before #6425 (audit on 70c2f70, finding 3).
    func testEveryTapAsksOneRouteAndATurnedOffLayerKeepsTheMomentItHad() {
        let matched = ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: 1_200, localEndChar: 1_260)
        let rows: [(String, ImportedCommentaryInterjection, ImportedCommentaryLayer, SharedMarginListPlay?)] = [
            ("matched, sender time, layer on", margin(senderMs: 95_000, matched), layer(), .textPassage),
            ("matched, no sender time, layer on", margin(matched), layer(), .textPassage),
            ("matched, sender time, layer off", margin(senderMs: 95_000, matched), layer(on: false), .moment),
            ("matched, no sender time, layer off", margin(matched), layer(on: false), .textPassage),
            ("matched, sender time, item not in the Library", margin(senderMs: 95_000, matched), layer(itemId: nil), .textPassage),
            ("ambiguous text, sender time", margin(senderMs: 95_000, .init(evidenceClass: .articleTextVerified, localStartChar: 3, isAmbiguous: true)), layer(), .moment),
            ("podcast match", margin(.init(evidenceClass: .exactEdition, localMediaTimeMs: 33_000)), layer(), .moment),
            ("unmatched, sender time", margin(senderMs: 302_926, .init(evidenceClass: .unresolved)), layer(), .moment),
            ("unmatched, no time", margin(.init(evidenceClass: .unresolved)), layer(), nil),
        ]
        for (label, interjection, layer, expected) in rows {
            XCTAssertEqual(SharedMarginListPlay.route(interjection, in: layer), expected, label)
        }
        // The Margins tab's button follows the route: a turned-off layer's Margin with the sender's time still plays its moment.
        XCTAssertTrue(SharedMarginListPlay.canGo(margin(senderMs: 95_000, matched), in: layer(on: false)))
        XCTAssertFalse(SharedMarginListPlay.canGo(margin(matched), in: layer(on: false)), "no time and the layer off: nowhere to go")
    }

    /// The passage route reads the selected item's prompts and starts the Margin's item only when the session is not on it.
    /// So with the session already on the Margin's item but another page selected, a Margin with the sender's time plays its
    /// moment, as before #6425, instead of being refused.
    func testATapRouteGivenWhatIsOpen() {
        let matched = margin(senderMs: 95_000, .init(evidenceClass: .articleTextVerified, localStartChar: 1_200, localEndChar: 1_260))
        let textOnly = margin(.init(evidenceClass: .articleTextVerified, localStartChar: 1_200, localEndChar: 1_260))
        let rows: [(String, ImportedCommentaryInterjection, String?, String, SharedMarginListPlay?)] = [
            ("its item playing and selected", matched, "item-1", "item-1", .textPassage),
            ("another item playing, its page selected", matched, "item-2", "item-1", .textPassage),
            ("nothing playing, its page selected", matched, nil, "item-1", .textPassage),
            ("another item playing and selected", matched, "item-2", "item-2", .textPassage),
            ("its item playing, another page selected", matched, "item-1", "item-2", .moment),
            ("its item playing, another page selected, no sender time", textOnly, "item-1", "item-2", .textPassage),
        ]
        for (label, interjection, session, selected, expected) in rows {
            XCTAssertEqual(SharedMarginListPlay.route(interjection, in: layer(), sessionItemId: session, selectedItemId: selected), expected, label)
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
