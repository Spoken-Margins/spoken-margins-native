import Foundation
import SessionKit
import SessionKitSharing
import XCTest

// #6468: an AI's stop can say where the useful part of a source ends (`"end": true`). It is placed like any stop and
// stored in the set as `end-stop-N`, but it is never a place to go to: Play the Stops, Next Stop and the trail's count
// pass over it. Its card says "Good part ends here" and offers Skip the Rest; nothing skips by itself.

private let quote = "The case for a fast takeoff rests almost entirely on one assumption"
private let repeatQuote = "As I said in my talk last year, the technium wants what life wants"

private func list(_ stops: String) throws -> StopLayerReply {
    let json = """
    { "schemaVersion": "spoken-margins.link-list.v1", "by": "Claude", "title": "Chips",
      "entries": [ { "url": "https://example.org/a", "stops": [ \(stops) ] } ] }
    """
    guard case .linkList(let file) = LinkListFile.recognize(Data(json.utf8)), let reply = file.stopReply else {
        throw XCTSkip("not read")
    }
    return reply
}

final class StopEndMarkFormatTests: XCTestCase {
    func testEndIsReadOnlyFromAJSONTrue() throws {
        let rows: [(String, Bool)] = [("true", true), ("false", false), ("\"true\"", false), ("1", false), ("null", false), ("\"yes\"", false)]
        for (value, expected) in rows {
            let reply = try list("{ \"quote\": \"\(quote)\", \"note\": \"Why\", \"end\": \(value) }")
            XCTAssertEqual(reply.entries.first?.stops.first?.end, expected, value)
        }
        let plain = try list("{ \"quote\": \"\(quote)\", \"note\": \"Why\" }")
        XCTAssertEqual(plain.entries.first?.stops.first?.end, false, "a missing field is an ordinary stop")
    }

    func testEndWinsOverHeard() throws {
        let reply = try list("{ \"quote\": \"\(quote)\", \"note\": \"Why\", \"heard\": true, \"end\": true }")
        let stop = try XCTUnwrap(reply.entries.first?.stops.first)
        XCTAssertTrue(stop.end)
        XCTAssertFalse(stop.heard)
    }

    func testAnEndMarkKeepsTheQuoteRules() throws {
        let reply = try list("{ \"quote\": \"Too short\", \"note\": \"Why\", \"end\": true }")
        XCTAssertEqual(reply.entries.first?.stops, [])
        XCTAssertEqual(reply.entries.first?.dropped.first?.reason, StopLayerReply.shortWordsReason)
    }

    func testASetWithoutAnEndHashesAsBeforeAndOneWithAnEndIsItsOwnSet() throws {
        let plain = try list("{ \"quote\": \"\(quote)\", \"note\": \"Why\" }")
        let marked = try list("{ \"quote\": \"\(quote)\", \"note\": \"Why\", \"end\": true }")
        let entry = try XCTUnwrap(plain.entries.first)
        // The digest a set stored before #6468 has: SHA-256 of item, by and "quote␟note", with the AI prefix.
        let before = StopLayerPlan.digest(itemId: "i", reply: plain, entry: entry)
        XCTAssertEqual(before, StopLayerPlan.digest(itemId: "i", reply: plain, entry: StopLayerReply.Entry(
            url: entry.url, title: entry.title, stops: [StopLayerReply.Stop(quote: quote, note: "Why")])))
        XCTAssertNotEqual(before, StopLayerPlan.digest(itemId: "i", reply: marked, entry: try XCTUnwrap(marked.entries.first)))
    }
}

final class StopEndMarkStorageTests: XCTestCase {
    private let lead = "An opening paragraph that sets the scene for the reader. "
    private var text: String { lead + quote + " and the claim goes on. " + repeatQuote + " and so it repeats." }

    private func made(_ stops: [StopLayerReply.Stop]) -> (preview: StopLayerPlan.Preview, layer: ImportedCommentaryLayer, stops: [ImportedCommentaryInterjection]) {
        let item = StopLayerPlan.ItemText(id: "art", title: "Article", text: text, chapters: [])
        let reply = StopLayerReply(by: "Claude", entries: [.init(url: nil, title: "Article", stops: stops)])
        let preview = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: [])
        let made = StopLayerPlan.records(for: preview, layerId: "L", identity: SharedItemIdentity(itemType: .text, title: "Article"),
                                         now: Date(timeIntervalSince1970: 0))
        return (preview, made.layer, made.stops)
    }

    func testAnEndMarkIsStoredAsAnEndStopAndListedAsOne() throws {
        let set = made([.init(quote: quote, note: "The claim"), .init(quote: repeatQuote, note: "Repeats his 2016 talk", end: true)])
        XCTAssertEqual(set.stops.map(\.packageScopedId), ["stop-1", "end-stop-2"])
        XCTAssertEqual(set.stops.map(\.isEndStop), [false, true])
        XCTAssertEqual(set.stops.map(\.isHeardStop), [false, false])
        XCTAssertEqual(set.preview.rows.map(\.end), [false, true])
        let row = try XCTUnwrap(set.preview.rows.last)
        XCTAssertTrue(row.footnote.hasPrefix("Good part ends here \u{B7} "), row.footnote)
        XCTAssertTrue(row.accessibilityLabel.contains("Good part ends here. Repeats his 2016 talk"), row.accessibilityLabel)
        // Manage reads the stored set back with the mark.
        let managed = StopLayerPlan.managed(
            layer: set.layer, records: set.stops,
            item: StopLayerPlan.ItemText(id: "art", title: "Article", text: text, chapters: []))
        XCTAssertEqual(managed.rows.map(\.end), [false, true])
    }

    func testATrailPassesOverAnEndMarkButItsCardOffersToMoveOn() throws {
        let set = made([.init(quote: quote, note: "The claim"), .init(quote: repeatQuote, note: "Repeats his 2016 talk", end: true)])
        let rows = set.stops.map { SharedMarginRow(interjection: $0, layer: set.layer, itemTitle: "Article") }
        let trail = CollectionStopTrail.make(collectionID: "c", entries: [.init(itemID: "art", isFinished: false)], rows: rows)
        XCTAssertEqual(trail.stops.map(\.note), ["The claim"], "the end mark is not a stop to go to")
        XCTAssertEqual(trail.ends.map(\.note), ["Repeats his 2016 talk"])
        XCTAssertEqual(CollectionStopTrail.rowLine(trail.sources[0]), "1 stop")
        let end = try XCTUnwrap(trail.ends.first)
        XCTAssertTrue(end.isEnd)
        XCTAssertEqual(trail.stop(id: end.id), end)
        XCTAssertEqual(trail.cardPosition(for: end), "Good part ends here")
        XCTAssertNil(trail.nextTitle(for: end), "nothing ahead: the source plays on, no button")
        XCTAssertEqual(trail.caption(for: trail.stops[0]), "STOP 1 OF 1 \u{B7} LAST STOP")
    }
}

final class StopEndMarkTrailTests: XCTestCase {
    private func stop(_ id: String, _ item: String, _ at: Int, end: Bool = false, heard: Bool = false) -> CollectionStopTrail.Stop {
        .init(id: id, itemID: item, position: at, usesTextPositions: false, heard: heard, isApproximate: true, note: id, isEnd: end)
    }

    // a: a stop, then where its good part ends, then a later stop past the repeat. b: a stop, then its end. c: one stop.
    private var trail: CollectionStopTrail {
        CollectionStopTrail(collectionID: "c", sources: [
            .init(itemID: "a", isFinished: false, stops: [stop("a3", "a", 900_000), stop("aEnd", "a", 300_000, end: true), stop("a1", "a", 60_000)]),
            .init(itemID: "b", isFinished: false, stops: [stop("bEnd", "b", 400_000, end: true, heard: true), stop("b1", "b", 10_000)]),
            .init(itemID: "done", isFinished: true, stops: [stop("d1", "done", 5_000)]),
            .init(itemID: "c", isFinished: false, stops: [stop("c1", "c", 20_000)]),
        ])
    }

    func testEndMarksAreNotCountedOrGoneTo() {
        XCTAssertEqual(trail.stops.map(\.id), ["a1", "a3", "b1", "d1", "c1"])
        XCTAssertEqual(trail.ends.map(\.id), ["aEnd", "bEnd"])
        XCTAssertEqual(trail.position(of: "b1"), "3 of 5")
        XCTAssertNil(trail.number(of: "aEnd"))
        XCTAssertEqual(trail.next(after: "a1")?.id, "a3", "Next Stop never lands on where the good part ends")
        XCTAssertEqual(trail.start(savedPlaces: ["a": 200_000])?.id, "a3")
        XCTAssertEqual(trail.current(itemID: "a", playhead: 400_000)?.id, "a1", "the mini-player names the last real stop")
        XCTAssertEqual(trail.queuedItemIDs(after: "a"), ["b", "c"])
    }

    func testMovingOnFromAnEndMark() throws {
        let aEnd = try XCTUnwrap(trail.stop(id: "aEnd")), bEnd = try XCTUnwrap(trail.stop(id: "bEnd"))
        XCTAssertEqual(trail.next(after: "aEnd")?.id, "a3", "a later stop in the same source comes first")
        let close = CollectionStopTrail(collectionID: "c", sources: [
            .init(itemID: "a", isFinished: false, stops: [stop("e", "a", 100_000, end: true), stop("x", "a", 101_000)]),
        ])
        XCTAssertEqual(close.next(after: "e")?.id, "x", "a stop just past the mark is still the next one")
        XCTAssertEqual(trail.nextTitle(for: aEnd), "Skip to Next Stop")
        XCTAssertEqual(trail.next(after: "bEnd")?.id, "c1", "else the next unfinished source, past a finished one")
        XCTAssertEqual(trail.nextTitle(for: bEnd), "Skip the Rest")
        XCTAssertFalse(bEnd.heard, "an end mark is never also heard before")
        XCTAssertEqual(trail.cardPosition(for: bEnd), "Good part ends here")
        XCTAssertEqual(trail.caption(for: bEnd), "GOOD PART ENDS HERE \u{B7} ABOUT HERE")
        XCTAssertNil(trail.cardPosition(for: stop("elsewhere", "z", 1, end: true)), "an end mark of another trail has no words here")
    }
}

final class StopEndMarkPromptTests: XCTestCase {
    func testTheResearchPromptAsksForAnEndOnlyWhereTheRestRepeats() throws {
        let text = AssistantSetupPrompt.make(
            job: .crashCourse(topic: "Chip export controls", level: .basics, pace: .longDay, quickFolderName: nil),
            date: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(text.contains("\"end\": true"))
        XCTAssertTrue(text.contains("Only when the rest of a source from some point on repeats"))
        XCTAssertTrue(text.contains("leave it out when the whole source is worth my time"))
        guard case .linkList(let list) = LinkListText.find(in: text) else { return XCTFail("the example block must read") }
        let stops = try XCTUnwrap(list.stopReply).entries.flatMap(\.stops)
        XCTAssertFalse(stops.contains(where: \.end), "the example never shows an end, so an AI doesn't copy one onto every source")
    }

    func testTheNextRoundAsksTheSameWay() {
        XCTAssertTrue(AssistantSetupPrompt.researchStopsParagraph.contains("\"end\": true"))
    }
}
