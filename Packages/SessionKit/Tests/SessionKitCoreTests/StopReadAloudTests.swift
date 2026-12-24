import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import XCTest

// #6476 (owner, 2026-12-18): "for these margins added by my AI, maybe I could discuss with it, or it could ask me if I
// wanted to hear its margins in line or just to be able to read them." A list's optional `readAloud` carries that answer,
// and the stop set it makes starts with that Autoplay. These run on the real stored set (SQLite), the way the app reads it.
final class StopReadAloudTests: XCTestCase {
    private var folder: URL!
    private var store: SQLiteSessionStore!
    private let identity = SharedItemIdentity(itemType: .text, canonicalURL: "https://example.org/rsi-review", title: "Essay")
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("stop-read-aloud-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private struct NotAList: Error { var raw: String? }

    private let quote = "The case for a fast takeoff rests almost entirely on one assumption"

    private func list(readAloud: String?) throws -> LinkListFile {
        let field = readAloud.map { ", \"readAloud\": \($0)" } ?? ""
        let json = """
            { "schemaVersion": "spoken-margins.link-list.v1", "by": "Claude"\(field), "entries": [
              { "url": "https://example.org/a", "stops": [ { "quote": "\(quote)", "note": "Why" } ] } ] }
            """
        guard case .linkList(let list) = LinkListFile.recognize(Data(json.utf8)) else { throw NotAList(raw: readAloud) }
        return list
    }

    /// The table of neighbouring inputs: only a JSON true or false is a choice, and a list never fails over it.
    func testOnlyAJSONBooleanIsAChoice() throws {
        let rows: [(String?, Bool?)] = [
            ("true", true), ("false", false), (nil, nil), ("null", nil), ("\"true\"", nil), ("\"aloud\"", nil),
            ("1", nil), ("0", nil), ("1.0", nil), ("[]", nil), ("{}", nil),
        ]
        for (raw, expected) in rows {
            let read = try list(readAloud: raw)
            let reply = try XCTUnwrap(read.stopReply, "\(raw ?? "absent"): the stops still arrive")
            XCTAssertEqual(reply.readAloud, expected, "readAloud \(raw ?? "absent")")
            XCTAssertEqual(reply.entries.first?.stops.count, 1)
            XCTAssertEqual(read.entries.map(\.url), ["https://example.org/a"], "the link is unchanged")
        }
        XCTAssertEqual(try list(readAloud: "true").stopReply?.revealMode, .guided)
        XCTAssertEqual(try list(readAloud: "false").stopReply?.revealMode, .companion, "what the menu's Off writes")
        XCTAssertNil(try list(readAloud: nil).stopReply?.revealMode)
    }

    private func reload(_ item: StopLayerPlan.ItemText)
        throws -> (layers: [ImportedCommentaryLayer], records: [String: [ImportedCommentaryInterjection]]) {
        let layers = try store.loadImportedCommentaryLayers(itemId: item.id)
        var records: [String: [ImportedCommentaryInterjection]] = [:]
        for layer in layers { records[layer.id] = try store.loadImportedCommentaryInterjections(layerId: layer.id) }
        return (layers, records)
    }

    private func friend(itemId: String, mode: ImportedCommentaryRevealMode) throws {
        let layer = ImportedCommentaryLayer(
            id: "friend", itemId: itemId, packageDigest: "sha256:friend", packageId: "p", itemIdentity: identity,
            displayLabel: "Sam", importedAt: now, sourceResolutionStatus: .resolved, isEnabled: true, revealMode: mode)
        let margin = ImportedCommentaryInterjection(
            id: "friend-1", layerId: "friend", packageScopedId: "m1", createdAt: now,
            anchorEvidence: PortableAnchorEvidence(anchorType: .text, exactText: "x"), approvedTranscript: "Worth hearing",
            resolution: ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: 10, localEndChar: 20))
        _ = try store.importCommentaryLayer(layer, interjections: [margin])
    }

    private func prompts(_ stored: (layers: [ImportedCommentaryLayer], records: [String: [ImportedCommentaryInterjection]])) -> [ImportedCommentaryPrompt] {
        StopCues.crossingPrompts(layers: stored.layers, recordsByLayerID: stored.records, durationMs: nil)
    }

    /// Read aloud, though the item's other Margins are set to the tone: the set's own choice wins for its stops.
    func testReadAloudStartsTheSetOnAndItsStopsAreRead() throws {
        let item = try LongEssay.item()
        try friend(itemId: item.id, mode: .companion)
        var reply = try LongEssay.briefReply()
        reply.readAloud = true
        let preview = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: [])
        XCTAssertEqual(preview.readingLine, "Claude's notes are read aloud when you reach them.")
        try StopLayerPlan.add(preview, identity: identity, store: store, now: now, newLayerId: "S1")

        let stored = try reload(item)
        XCTAssertEqual(stored.layers.first { $0.id == "S1" }?.revealMode, .guided, "stored, so a relaunch keeps it")
        let stops = prompts(stored)
        XCTAssertFalse(stops.isEmpty)
        XCTAssertTrue(stops.allSatisfy { StopCues.revealMode(for: $0, includesHeard: false) == .guided })
        XCTAssertTrue(stored.records["S1"]?.allSatisfy { !SharedMarginAudio.canOffer($0) } ?? false, "stored stops stay silent for go-to")
    }

    /// Only shown, though the item's other Margins auto-play: the menu reads Off for the stops, which get the tone.
    func testOnlyShownStartsTheSetOffWithTheTone() throws {
        let item = try LongEssay.item()
        try friend(itemId: item.id, mode: .guided)
        var reply = try LongEssay.briefReply()
        reply.readAloud = false
        let preview = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: [])
        XCTAssertEqual(preview.readingLine, "Claude's notes show with a tone when you reach them.")
        try StopLayerPlan.add(preview, identity: identity, store: store, now: now, newLayerId: "S1")

        let stored = try reload(item)
        XCTAssertEqual(stored.layers.first { $0.id == "S1" }?.revealMode, .companion)
        XCTAssertFalse(StopCues.autoplayIsOn(layers: stored.layers, recordsByLayerID: stored.records), "mixed reads Off, as the menu always has")
        XCTAssertTrue(prompts(stored).allSatisfy { StopCues.revealMode(for: $0, includesHeard: false) == .companion })
    }

    /// No word from the listener: exactly as before #6476, the set has no choice and follows the item.
    func testNoChoiceFollowsTheItem() throws {
        let item = try LongEssay.item()
        try friend(itemId: item.id, mode: .guided)
        let reply = try LongEssay.briefReply()
        XCTAssertNil(reply.readAloud)
        let preview = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: [])
        XCTAssertNil(preview.readingLine)
        try StopLayerPlan.add(preview, identity: identity, store: store, now: now, newLayerId: "S1")
        let stored = try reload(item)
        XCTAssertNil(stored.layers.first { $0.id == "S1" }?.revealMode)
        XCTAssertTrue(prompts(stored).allSatisfy { StopCues.revealMode(for: $0, includesHeard: false) == .guided })
    }

    /// A brief's stops that wait for their text keep the choice through placing.
    func testABriefsWaitingSetKeepsTheChoiceWhenPlaced() throws {
        let item = try LongEssay.item()
        var reply = try LongEssay.briefReply()
        reply.readAloud = false
        let library = [StopLayerPlan.Candidate(id: item.id, title: item.title, urls: ["https://example.org/rsi-review/"])]
        let attached = try StopLayerPlan.attachArrival(
            reply: reply, library: library, identity: { _ in self.identity }, text: { _ in nil }, store: store, now: now)
        XCTAssertEqual(attached.count, 1)
        let waiting = try XCTUnwrap(try store.loadImportedCommentaryLayers(itemId: item.id).first)
        XCTAssertEqual(waiting.revealMode, .companion)
        XCTAssertEqual(try StopLayerPlan.placeAllPending(layers: [waiting], text: { _ in item }, store: store), [item.id])
        XCTAssertEqual(try store.loadImportedCommentaryLayer(id: waiting.id)?.revealMode, .companion)
    }

    /// Add on a removed set brings it back with the new reply's choice; a reply with no choice keeps the set's.
    func testRestoringTakesTheNewChoiceOnlyWhenThereIsOne() throws {
        let item = try LongEssay.item()
        var reply = try LongEssay.briefReply()
        reply.readAloud = true
        try StopLayerPlan.add(
            StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: []),
            identity: identity, store: store, now: now, newLayerId: "S1")
        try StopLayerPlan.remove(layerId: "S1", store: store, now: now)

        var silent = reply
        silent.readAloud = nil
        let existing = try store.loadImportedCommentaryLayers(itemId: item.id).map { ($0, try store.loadImportedCommentaryInterjections(layerId: $0.id)) }
        XCTAssertEqual(try StopLayerPlan.add(
            StopLayerPlan.preview(reply: silent, entry: silent.entries[0], item: item, existing: existing),
            identity: identity, store: store, now: now), .restored(layerId: "S1"))
        XCTAssertEqual(try store.loadImportedCommentaryLayer(id: "S1")?.revealMode, .guided, "no word keeps the set's own")

        try StopLayerPlan.remove(layerId: "S1", store: store, now: now)
        var shown = reply
        shown.readAloud = false
        XCTAssertEqual(try StopLayerPlan.add(
            StopLayerPlan.preview(reply: shown, entry: shown.entries[0], item: item, existing: existing),
            identity: identity, store: store, now: now), .restored(layerId: "S1"))
        XCTAssertEqual(try store.loadImportedCommentaryLayer(id: "S1")?.revealMode, .companion)
    }

    func testTheReadingLineNamesWhoseNotes() {
        XCTAssertEqual(StopLayerPlan.readingLine(readAloud: true, contributor: "your AI"), "Your AI's notes are read aloud when you reach them.")
        XCTAssertEqual(StopLayerPlan.readingLine(readAloud: false, contributor: "a friend"), "Your friend's notes show with a tone when you reach them.")
        XCTAssertEqual(StopLayerPlan.readingLine(readAloud: true, contributor: "Claude"), "Claude's notes are read aloud when you reach them.")
    }

    /// The prompt asks the question and teaches a block the app reads with the choice in it; the brief only passes it on.
    func testThePromptsAskAndTeachReadAloud() throws {
        let prompt = GoodPartsPrompt.make(title: "Essay", source: .link("https://example.org/rsi-review"))
        XCTAssertTrue(prompt.contains(GoodPartsPrompt.readAloudQuestion))
        // The example leaves it out, so an AI copying it never answers for a listener who didn't say (review on the diff).
        guard case .linkList(let list) = LinkListText.find(in: prompt) else { return XCTFail("the example block must be readable") }
        XCTAssertNil(list.stopReply?.readAloud)
        XCTAssertTrue(GoodPartsPrompt.briefParagraph.contains(GoodPartsPrompt.readAloudLine))
        XCTAssertFalse(GoodPartsPrompt.briefParagraph.contains("questions"), "the brief never stops to ask")
    }
}
