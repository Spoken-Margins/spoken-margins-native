import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import XCTest

// Owner, 2026-12-18 (TestFlight 38.11): on an article whose stops came from Claude, Autoplay snapped back to Off after
// every tap, a stop made no sound when reached, every row said "Placed here" and "Heard" at 4% in. These run on the real
// stored stop set (`StopLayerPlan.add` into SQLite), the way the app reads it.
final class StopCuesTests: XCTestCase {
    private var folder: URL!
    private var store: SQLiteSessionStore!
    private let identity = SharedItemIdentity(itemType: .text, canonicalURL: "https://example.org/rsi-review", title: "Essay")
    private let now = Date(timeIntervalSince1970: 1_790_000_000)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("stop-cues-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// The item's stop set as the app's selected item holds it.
    private func storedStops() throws -> (item: StopLayerPlan.ItemText, layers: [ImportedCommentaryLayer], records: [String: [ImportedCommentaryInterjection]]) {
        let item = try LongEssay.item()
        let reply = try LongEssay.briefReply()
        let preview = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: [])
        try StopLayerPlan.add(preview, identity: identity, store: store, now: now, newLayerId: "S1")
        return try reload(item)
    }

    private func reload(_ item: StopLayerPlan.ItemText) throws
        -> (item: StopLayerPlan.ItemText, layers: [ImportedCommentaryLayer], records: [String: [ImportedCommentaryInterjection]]) {
        let layers = try store.loadImportedCommentaryLayers(itemId: item.id)
        var records: [String: [ImportedCommentaryInterjection]] = [:]
        for layer in layers { records[layer.id] = try store.loadImportedCommentaryInterjections(layerId: layer.id) }
        return (item, layers, records)
    }

    private func snapshot(textStart: Int) -> SessionSnapshot {
        var snapshot = SessionSnapshot()
        snapshot.itemId = "essay"
        snapshot.currentTextStart = textStart
        return snapshot
    }

    func testAutoplayChosenOnAStopSetReadsBackOn() throws {
        let stored = try storedStops()
        XCTAssertFalse(StopCues.autoplayIsOn(layers: stored.layers, recordsByLayerID: stored.records), "a new set starts Off")
        // The cause: stops are silent, so no stop layer can "play", and the old read found no layer at all.
        XCTAssertFalse(stored.layers.contains { SharedMarginPrompts.isLayerPlaybackEligible($0, records: stored.records[$0.id] ?? []) })

        // What the menu's On writes (`setImportedCommentaryAutoPlayEnabled`), then the screen's next read.
        for layer in stored.layers where layer.deletedAt == nil && layer.isEnabled {
            try ImportedLayerChange.apply(toLayerWithId: layer.id, on: store) { $0.revealMode = .guided }
        }
        let after = try reload(stored.item)
        XCTAssertTrue(StopCues.autoplayIsOn(layers: after.layers, recordsByLayerID: after.records), "On sticks")

        for layer in after.layers { try ImportedLayerChange.apply(toLayerWithId: layer.id, on: store) { $0.revealMode = .companion } }
        let off = try reload(stored.item)
        XCTAssertFalse(StopCues.autoplayIsOn(layers: off.layers, recordsByLayerID: off.records))
    }

    /// Audit on e379294: a stop set added next to a friend's layer set to auto-play turned the menu Off.
    func testANewStopSetTakesTheItemsAutoplay() throws {
        let item = try LongEssay.item()
        let friend = ImportedCommentaryLayer(
            id: "friend", itemId: item.id, packageDigest: "sha256:friend", packageId: "p", itemIdentity: identity,
            displayLabel: "Sam", importedAt: now, sourceResolutionStatus: .resolved, isEnabled: true, revealMode: .guided)
        let margin = ImportedCommentaryInterjection(
            id: "friend-1", layerId: "friend", packageScopedId: "m1", createdAt: now,
            anchorEvidence: PortableAnchorEvidence(anchorType: .text, exactText: "x"), approvedTranscript: "Worth hearing",
            resolution: ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: 10, localEndChar: 20))
        _ = try store.importCommentaryLayer(friend, interjections: [margin])
        let before = try reload(item)
        XCTAssertTrue(StopCues.autoplayIsOn(layers: before.layers, recordsByLayerID: before.records))

        let stored = try storedStops()
        XCTAssertNil(stored.layers.first { $0.isStopLayer }?.revealMode, "a new set has no choice of its own")
        XCTAssertTrue(StopCues.autoplayIsOn(layers: stored.layers, recordsByLayerID: stored.records), "still On")
        let prompts = StopCues.crossingPrompts(layers: stored.layers, recordsByLayerID: stored.records, durationMs: nil)
        XCTAssertFalse(prompts.isEmpty)
        XCTAssertTrue(prompts.allSatisfy { StopCues.revealMode(for: $0, includesHeard: false) == .guided }, "its stops are read")

        // With the friend's layer off (tone), the new set reads Off and its stops get the tone.
        try ImportedLayerChange.apply(toLayerWithId: "friend", on: store) { $0.revealMode = .companion }
        let off = try reload(item)
        XCTAssertFalse(StopCues.autoplayIsOn(layers: off.layers, recordsByLayerID: off.records))
        XCTAssertTrue(StopCues.crossingPrompts(layers: off.layers, recordsByLayerID: off.records, durationMs: nil)
            .allSatisfy { StopCues.revealMode(for: $0, includesHeard: false) == nil })
    }

    func testAStopReachedInPlayIsOfferedAndReadAloud() throws {
        let stored = try storedStops()
        let prompts = StopCues.crossingPrompts(layers: stored.layers, recordsByLayerID: stored.records, durationMs: nil)
        XCTAssertEqual(prompts.count, 3, "the three placed stops; unplaced ones have nowhere to be reached")
        XCTAssertTrue(prompts.allSatisfy { $0.interjection.readsAloud || !WrittenMarginSpeech.hasVoice(for: $0.interjection.approvedTranscript) })
        XCTAssertTrue(prompts.allSatisfy { $0.interjection.readAloudChoice }, "the copy reads aloud")
        // The stored stop stays silent, so going to it (Skim, a row, the trail) still lands with no voice.
        XCTAssertTrue(stored.records["S1"]!.allSatisfy { !$0.readAloudChoice })

        let first = try XCTUnwrap(prompts.first?.interjection.resolution.localStartChar)
        let crossed = SharedMarginPrompts.crossed(prompts: prompts, previous: snapshot(textStart: first - 40), current: snapshot(textStart: first + 5))
        XCTAssertEqual(crossed.map(\.id), [prompts[0].id])
        XCTAssertTrue(SharedMarginPrompts.crossed(prompts: prompts, previous: snapshot(textStart: 0), current: snapshot(textStart: 10)).isEmpty)

        // The stop the listener just went to keeps its own card: it isn't offered again.
        let landed = StopCues.crossingPrompts(
            layers: stored.layers, recordsByLayerID: stored.records, durationMs: nil, excluding: prompts[0].interjection.id)
        XCTAssertFalse(landed.contains { $0.id == prompts[0].id })
    }

    func testAStopFollowsAutoplayEvenUnderUnheard() throws {
        let stored = try storedStops()
        let prompt = try XCTUnwrap(StopCues.crossingPrompts(layers: stored.layers, recordsByLayerID: stored.records, durationMs: nil).first)
        XCTAssertFalse(prompt.interjection.isNewToListener, "stops are stored as heard, so they are never new anywhere")
        var guided = prompt.layer
        guided.revealMode = .guided
        let onPrompt = ImportedCommentaryPrompt(layer: guided, interjection: prompt.interjection, index: 1, count: 1)
        XCTAssertEqual(StopCues.revealMode(for: onPrompt, includesHeard: false), .guided, "Unheard Margins still reads a stop")
        XCTAssertNil(StopCues.revealMode(for: prompt, includesHeard: false), "a new set is Off: the tone")

        // A friend's heard Margin under "Unheard" still gets the tone, as before.
        let friend = ImportedCommentaryLayer(
            id: "friend", itemId: guided.itemId, packageDigest: "sha256:friend", packageId: "p", itemIdentity: identity,
            displayLabel: "Sam", importedAt: now, isEnabled: true, revealMode: .guided)
        let friendPrompt = ImportedCommentaryPrompt(layer: friend, interjection: prompt.interjection, index: 1, count: 1)
        XCTAssertEqual(StopCues.revealMode(for: friendPrompt, includesHeard: false), .companion)
        XCTAssertEqual(StopCues.revealMode(for: friendPrompt, includesHeard: true), .guided)
    }

    func testTextPlaceSaysWhereAStopSits() throws {
        let stored = try storedStops()
        let text = stored.item.text
        for record in stored.records["S1"]! where SharedMarginPrompts.isPlayable(record.resolution) {
            let start = try XCTUnwrap(record.resolution.localStartChar)
            let words = try XCTUnwrap(StopCues.textPlace(startChar: start, textLength: text.count, chapters: stored.item.chapters))
            XCTAssertTrue(words.hasSuffix("\(start * 100 / text.count)%"), words)
            XCTAssertNotEqual(words, SharedMarginPlacementWording.placed)
        }
        XCTAssertEqual(StopCues.textPlace(startChar: 400, textLength: 10_000), "4%")
        XCTAssertEqual(StopCues.textPlace(startChar: 0, textLength: 10_000), "0%")
        XCTAssertEqual(StopCues.textPlace(startChar: 10_000, textLength: 10_000), "100%")
        XCTAssertEqual(StopCues.textPlace(startChar: 20_000, textLength: 10_000), "100%")
        XCTAssertNil(StopCues.textPlace(startChar: nil, textLength: 10_000))
        XCTAssertNil(StopCues.textPlace(startChar: 5, textLength: nil))
        XCTAssertNil(StopCues.textPlace(startChar: 5, textLength: 0))
        XCTAssertNil(StopCues.textPlace(startChar: -1, textLength: 10))
        let chapters = [
            Chapter(id: "a", title: "Intro", startChar: 0, endChar: 100, percent: 0),
            Chapter(id: "b", title: "  Pricing ", startChar: 100, endChar: 1_000, percent: 10),
            Chapter(id: "c", title: "", startChar: 900, endChar: 1_000, percent: 90),
        ]
        XCTAssertEqual(StopCues.textPlace(startChar: 50, textLength: 1_000, chapters: chapters), "Intro · 5%")
        XCTAssertEqual(StopCues.textPlace(startChar: 100, textLength: 1_000, chapters: chapters), "Pricing · 10%")
        XCTAssertEqual(StopCues.textPlace(startChar: 950, textLength: 1_000, chapters: chapters.reversed()), "95%", "a blank title says the percent alone")
    }
}
