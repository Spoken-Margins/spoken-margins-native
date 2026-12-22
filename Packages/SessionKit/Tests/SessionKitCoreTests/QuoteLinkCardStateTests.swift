import Foundation
import SessionKit
import SessionKitSharing
import XCTest

/// #6376: the quote link card's words and states (Design "Screens"), and the kept notes' stop layer (Design "After Keep").
final class QuoteLinkCardStateTests: XCTestCase {
    private let tenWords = "nobody expected the batteries to carry texas that winter at all"

    private func link(_ fragment: String) throws -> QuoteLink {
        guard case .success(let link) = QuoteLink.parse(fragment: fragment) else { throw XCTSkip("parse refused \(fragment)") }
        return link
    }

    private func threeStops() throws -> QuoteLink {
        try link("episode=https%3A%2F%2Fa.example%2Fep.mp3&at=23:10&quote=\(tenWords.replacingOccurrences(of: " ", with: "+"))"
            + "&note=The+turn&by=Claude&at2=31:05&note2=Where+she+disagrees&at3=47:40&note3=Skip+the+sponsor")
    }

    // MARK: - Words

    func testEyebrowHedgesBy() throws {
        XCTAssertEqual(QuoteLinkCardState(link: try threeStops(), finding: .finding).eyebrow, "Says it's from Claude")
        let anonymous = try link("episode=https%3A%2F%2Fa.example%2Fep.mp3&note=Why")
        XCTAssertEqual(QuoteLinkCardState(link: anonymous, finding: .finding).eyebrow, "From a link")
    }

    func testStatusLineForEachState() throws {
        let link = try threeStops()
        XCTAssertEqual(QuoteLinkCardState(link: link, finding: .finding).statusText, "Finding these words…")
        XCTAssertEqual(QuoteLinkCardState(link: link, finding: .found(startMs: 1_492_000)).statusText, "Starts at 24:52")
        XCTAssertEqual(QuoteLinkCardState(link: link, finding: .found(startMs: 3_723_000)).statusText, "Starts at 1:02:03")
        XCTAssertEqual(QuoteLinkCardState(link: link, finding: .aboutHere(atMs: 1_390_000)).statusText,
                       "About here. I couldn't hear these words.")
    }

    /// Addendum point 2: a link that came in during a recording was never listened for, so the card never says it
    /// couldn't hear the words.
    func testAQuoteNothingListenedForIsThePlainAboutHere() throws {
        let state = QuoteLinkCardState(link: try threeStops(), finding: .aboutHere(atMs: 1_390_000, listened: false))
        XCTAssertEqual(state.statusText, "About here.")
        XCTAssertTrue(state.accessibilityLabel.hasSuffix(". About here."), state.accessibilityLabel)
        XCTAssertFalse(state.accessibilityLabel.contains("Couldn't hear"))
        XCTAssertEqual(state.keep, .keep)
    }

    func testANoteOnlyLinkIsNeverListenedForAndOpensAtItsPlace() throws {
        let noteOnly = try link("episode=https%3A%2F%2Fa.example%2Fep.mp3&at=90&note=Why")
        XCTAssertFalse(QuoteLinkCardState.listensFor(noteOnly))
        XCTAssertEqual(QuoteLinkCardState.opening(noteOnly, estimateMs: 90_000), .aboutHere(atMs: 90_000))
        XCTAssertEqual(QuoteLinkCardState(link: noteOnly, finding: .aboutHere(atMs: 90_000)).statusText, "About here.")
        let noTime = try link("episode=https%3A%2F%2Fa.example%2Fep.mp3&note=Why")
        XCTAssertEqual(QuoteLinkCardState(link: noTime, finding: QuoteLinkCardState.opening(noTime, estimateMs: 0)).statusText,
                       "Starts at 0:00")
        // A quote too short to look for (Default taken 6) is a note-only stop for the card.
        let short = try link("episode=https%3A%2F%2Fa.example%2Fep.mp3&at=90&quote=too+short&note=Why")
        XCTAssertFalse(QuoteLinkCardState.listensFor(short))
        XCTAssertNil(QuoteLinkCardState(link: short, finding: .aboutHere(atMs: 90_000)).shownQuote)
        XCTAssertTrue(QuoteLinkCardState.listensFor(try threeStops()))
        XCTAssertEqual(QuoteLinkCardState.opening(try threeStops(), estimateMs: 5), .finding)
    }

    func testQuoteMarksAtTheEndsAreStrippedThenCurled() throws {
        for raw in ["\"\(tenWords)\"", "“\(tenWords)”", "'\(tenWords)'", " \(tenWords) ", "«\(tenWords)»"] {
            let made = try link("episode=https%3A%2F%2Fa.example%2Fep.mp3&quote="
                + raw.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
            XCTAssertEqual(QuoteLinkCardState(link: made, finding: .finding).shownQuote, "“\(tenWords)”", raw)
        }
    }

    func testMoreLine() throws {
        let state = QuoteLinkCardState(link: try threeStops(), finding: .found(startMs: 0))
        XCTAssertEqual(state.moreLine(), "2 more link notes · 31:05, 47:40")
        XCTAssertEqual(state.moreLine(compact: true), "2 more link notes")
        let one = try link("episode=https%3A%2F%2Fa.example%2Fep.mp3&note=a&at2=31:05&note2=b")
        XCTAssertEqual(QuoteLinkCardState(link: one, finding: .finding).moreLine(), "1 more link note · 31:05")
        let unplaced = try link("episode=https%3A%2F%2Fa.example%2Fep.mp3&note=a&note2=b&note3=c")
        XCTAssertEqual(QuoteLinkCardState(link: unplaced, finding: .finding).moreLine(), "2 more link notes")
        let single = try link("episode=https%3A%2F%2Fa.example%2Fep.mp3&note=a")
        XCTAssertNil(QuoteLinkCardState(link: single, finding: .finding).moreLine())
    }

    func testKeepHiddenWhileFindingAndKeptIsInert() throws {
        let link = try threeStops()
        XCTAssertEqual(QuoteLinkCardState(link: link, finding: .finding).keep, .hidden)
        XCTAssertEqual(QuoteLinkCardState(link: link, finding: .found(startMs: 1)).keep, .keep)
        XCTAssertEqual(QuoteLinkCardState(link: link, finding: .aboutHere(atMs: 1)).keep, .keep)
        XCTAssertEqual(QuoteLinkCardState(link: link, finding: .finding, isKept: true).keep, .kept)
        let noNotes = try self.link("episode=https%3A%2F%2Fa.example%2Fep.mp3&quote=\(tenWords.replacingOccurrences(of: " ", with: "+"))")
        XCTAssertEqual(QuoteLinkCardState(link: noNotes, finding: .found(startMs: 1)).keep, .hidden, "nothing to keep")
    }

    func testBannerAndVoiceOver() throws {
        XCTAssertEqual(QuoteLinkCardState.keptBanner(count: 3), "3 link notes kept")
        XCTAssertEqual(QuoteLinkCardState.keptBanner(count: 1), "1 link note kept")
        let state = QuoteLinkCardState(link: try threeStops(), finding: .found(startMs: 1_492_000))
        XCTAssertEqual(state.accessibilityLabel, "Quote the link says is from Claude: \(tenWords). Starts at 24 minutes 52.")
        XCTAssertTrue(QuoteLinkCardState(link: try threeStops(), finding: .aboutHere(atMs: 0)).accessibilityLabel
            .hasSuffix("About here. Couldn't hear these words."))
    }

    // MARK: - Keep: the stop layer

    private let identity = SharedItemIdentity(itemType: .podcast, title: "The Grid", enclosureURL: "https://a.example/ep.mp3")

    func testKeepStoresOneSilentStopLayerPlacedByTime() throws {
        let store = InMemorySessionRepository()
        let link = try threeStops()
        let result = try QuoteLinkStops.keep(link: link, itemId: "item", identity: identity,
                                             first: .init(mediaTimeMs: 1_492_000, heard: true), store: store, now: Date(), newLayerId: "L")
        XCTAssertEqual(result, .added(layerId: "L", count: 3))
        let layer = try XCTUnwrap(try store.loadImportedCommentaryLayer(id: "L"))
        XCTAssertTrue(layer.isStopLayer, "a stop layer: never in a packet, an export or a share link")
        XCTAssertEqual(layer.stopMaker, .ai)
        XCTAssertEqual(layer.stopContributorName, "Claude")
        XCTAssertEqual([layer].friendLayers, [])
        let stops = try store.loadImportedCommentaryInterjections(layerId: "L").sorted { $0.packageScopedId < $1.packageScopedId }
        XCTAssertEqual(stops.map(\.packageScopedId), ["stop-1", "stop-2", "stop-3"])
        XCTAssertEqual(stops.map(\.approvedTranscript), ["The turn", "Where she disagrees", "Skip the sponsor"])
        XCTAssertEqual(stops.map(\.resolution.localMediaTimeMs), [1_492_000, 1_865_000, 2_860_000])
        XCTAssertEqual(stops.map(\.resolution.evidenceClass), [.transcriptVerified, .timestampFallback, .timestampFallback])
        XCTAssertTrue(stops.allSatisfy { $0.senderReadAloud == false && $0.firstHeardAt != nil && $0.audioPath == nil })
        XCTAssertTrue(stops.allSatisfy { SharedMarginPlacementStatus.isPlaced($0.resolution) })
        XCTAssertTrue(try QuoteLinkStops.isKept(link: link, itemId: "item", store: store))
    }

    func testTheSameLinkKeptTwiceIsOneLayerAndUndoBringsItBackOnKeep() throws {
        let store = InMemorySessionRepository()
        let link = try threeStops()
        let first = QuoteLinkStops.Place(mediaTimeMs: 1_390_000, heard: false)
        XCTAssertEqual(try QuoteLinkStops.keep(link: link, itemId: "item", identity: identity, first: first, store: store, now: Date(), newLayerId: "L"),
                       .added(layerId: "L", count: 3))
        XCTAssertEqual(try QuoteLinkStops.keep(link: link, itemId: "item", identity: identity, first: first, store: store, now: Date(), newLayerId: "M"),
                       .alreadyThere(layerId: "L"))
        try QuoteLinkStops.remove(layerId: "L", store: store, now: Date())
        XCTAssertFalse(try QuoteLinkStops.isKept(link: link, itemId: "item", store: store))
        XCTAssertEqual(try QuoteLinkStops.keep(link: link, itemId: "item", identity: identity, first: first, store: store, now: Date(), newLayerId: "N"),
                       .restored(layerId: "L", count: 3))
        XCTAssertEqual(try store.loadImportedCommentaryLayers(itemId: "item").count, 1)
    }

    func testOnlyStopsWithANoteAreKeptAndAnUnplacedStopStaysUnplaced() throws {
        let made = try link("episode=https%3A%2F%2Fa.example%2Fep.mp3&quote=\(tenWords.replacingOccurrences(of: " ", with: "+"))"
            + "&note2=No+time+given&at3=10&quote3=\(tenWords.replacingOccurrences(of: " ", with: "+"))")
        let records = QuoteLinkStops.records(link: made, itemId: "item", identity: identity,
                                             first: .init(mediaTimeMs: 5_000, heard: true), layerId: "L", now: Date())
        XCTAssertEqual(records.stops.map(\.packageScopedId), ["stop-2"])
        XCTAssertNil(records.stops[0].resolution.localMediaTimeMs)
        XCTAssertEqual(records.stops[0].resolution.evidenceClass, .unresolved)
    }

    func testTheTextPlacementPassNeverRePlacesKeptNotes() throws {
        // A podcast item that has, or later gets, text must keep its notes' times: the pass that places stop layers in
        // an item's text skips a kept quote link whatever the edition.
        let records = QuoteLinkStops.records(link: try threeStops(), itemId: "item", identity: identity,
                                             first: .init(mediaTimeMs: 5_000, heard: true), layerId: "L", now: Date())
        XCTAssertTrue(QuoteLinkStops.isTimePlaced(records.layer))
        XCTAssertTrue(records.layer.isStopLayer)
        let edition = PortableArticleAnchorResolver.exactEditionSHA256("some transcript text")
        XCTAssertFalse(StopLayerPlan.needsPlacement(records.layer, textEditionSHA256: edition))
        var pending = records.layer
        pending.sourceResolutionStatus = .pending
        XCTAssertFalse(StopLayerPlan.needsPlacement(pending, textEditionSHA256: edition))
    }

    func testTheDigestNamesTheItemAndTheLink() throws {
        let link = try threeStops()
        let digest = QuoteLinkStops.digest(itemId: "item", link: link)
        XCTAssertTrue(digest.hasPrefix(ImportedCommentaryLayer.stopLayerDigestPrefix(.ai)))
        XCTAssertNotEqual(digest, QuoteLinkStops.digest(itemId: "other", link: link))
        var changed = link
        changed.stops[0].note = "Another note"
        XCTAssertNotEqual(digest, QuoteLinkStops.digest(itemId: "item", link: changed))
        XCTAssertEqual(digest, QuoteLinkStops.digest(itemId: "item", link: link))
    }
}
