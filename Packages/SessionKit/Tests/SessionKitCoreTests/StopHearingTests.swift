import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import XCTest

/// Listening for an "About here" link-list stop after the listener goes to it (#6505).
final class StopHearingTests: XCTestCase {
    private let quote = "the case for a fast takeoff rests almost entirely on one assumption"

    func testAHeardStopStaysAboutHereAtItsNewTime() {
        for copy in ["100", nil] {
            let heard = StopHearing.resolution(startMs: 90_000, copy: copy)
            XCTAssertEqual(StopLayerPlan.placement(heard), .placedAt(ms: 90_000), "copy \(copy ?? "stream")")
            XCTAssertTrue(heard.isApproximatePlacement, "a podcast stop is never made exact (link-list rule 9)")
        }
    }

    func testOnlyAStopStillPlacedByAGuessIsListenedFor() {
        let guess = ImportedAnchorResolution(evidenceClass: .timestampFallback, localMediaTimeMs: 60_000)
        XCTAssertEqual(
            StopHearing.request(for: stop(guess), in: layer(), copy: nil),
            StopHearing.Request(quote: quote, estimateMs: 60_000))
        let byTranscript = ImportedAnchorResolution(evidenceClass: .mapInterpolated, localMediaTimeMs: 60_000)
        XCTAssertNotNil(StopHearing.request(for: stop(byTranscript), in: layer(), copy: nil))
        // Not again in the copy it was heard in; again in a download, a replaced download, or a stream after a file.
        let streamed = StopHearing.resolution(startMs: 90_000, copy: nil)
        XCTAssertNil(StopHearing.request(for: stop(streamed), in: layer(), copy: nil))
        XCTAssertNotNil(StopHearing.request(for: stop(streamed), in: layer(), copy: "100"))
        let filed = StopHearing.resolution(startMs: 90_000, copy: "100")
        XCTAssertNil(StopHearing.request(for: stop(filed), in: layer(), copy: "100"))
        XCTAssertNotNil(StopHearing.request(for: stop(filed), in: layer(), copy: "200"))
        XCTAssertNotNil(StopHearing.request(for: stop(filed), in: layer(), copy: nil))
        // A passage in text, an unplaced stop, a set the listener turned off, and the doors that listen by themselves.
        let text = ImportedAnchorResolution(evidenceClass: .mapInterpolated, localStartChar: 4, localMediaTimeMs: 60_000)
        XCTAssertNil(StopHearing.request(for: stop(text), in: layer(), copy: "100"))
        XCTAssertNil(StopHearing.request(
            for: stop(ImportedAnchorResolution(evidenceClass: .unresolved)), in: layer(), copy: "100"))
        XCTAssertNil(StopHearing.request(for: stop(guess), in: layer(enabled: false), copy: "100"))
        XCTAssertNil(StopHearing.request(
            for: stop(guess), in: layer(packageId: PodcastTasterStops.packageIdPrefix + "a"), copy: "100"))
        XCTAssertNil(StopHearing.request(
            for: stop(guess), in: layer(packageId: QuoteLinkStops.packageIdPrefix + "a"), copy: "100"))
    }

    func testTheHeardTimeIsStoredAndATranscriptDoesNotMoveIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stop-hearing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
        let guess = ImportedAnchorResolution(evidenceClass: .timestampFallback, localMediaTimeMs: 60_000)
        _ = try store.importCommentaryLayer(layer(), interjections: [stop(guess)])

        XCTAssertTrue(try StopHearing.moveToHeard(
            startMs: 241_000, copy: "100", stopId: "l:stop-1", layerId: "l", store: store))
        let saved = try XCTUnwrap(store.loadImportedCommentaryInterjections(layerId: "l").first)
        XCTAssertEqual(saved.resolution, StopHearing.resolution(startMs: 241_000, copy: "100"))

        let text = StopLayerPlan.ItemText(
            id: "item", title: "Episode", text: quote, chapters: [],
            audio: .init(segments: [.init(startChar: 0, endChar: quote.count, startMs: 5_000, endMs: 9_000)],
                         chapters: [], durationMs: 600_000))
        let placed = StopLayerPlan.placePending(layer: layer(), records: [saved], item: text)
        XCTAssertEqual(placed.stops.first?.resolution, saved.resolution)
        XCTAssertEqual(placed.layer.sourceResolutionStatus, ImportedSourceResolutionStatus.resolved)

        XCTAssertFalse(try StopHearing.moveToHeard(
            startMs: 1, copy: "100", stopId: "l:stop-1", layerId: "l", store: store), "already heard in the file")
    }

    func testAHeardTimeThatWouldPassAnotherStopIsNotStored() throws {
        let store = InMemorySessionRepository()
        var later = stop(ImportedAnchorResolution(evidenceClass: .timestampFallback, localMediaTimeMs: 200_000))
        later = ImportedCommentaryInterjection(
            id: "l:stop-2", layerId: "l", packageScopedId: "stop-2", createdAt: later.createdAt,
            anchorEvidence: later.anchorEvidence, approvedTranscript: "two", audioPath: nil, resolution: later.resolution)
        let guess = ImportedAnchorResolution(evidenceClass: .timestampFallback, localMediaTimeMs: 60_000)
        _ = try store.importCommentaryLayer(layer(), interjections: [stop(guess), later])

        XCTAssertFalse(try StopHearing.moveToHeard(
            startMs: 241_000, copy: "100", stopId: "l:stop-1", layerId: "l", store: store))
        XCTAssertTrue(try StopHearing.moveToHeard(
            startMs: 180_000, copy: "100", stopId: "l:stop-1", layerId: "l", store: store))
    }

    func testNoPodcastPlacementPassOrEditionResetTouchesAStopSet() throws {
        let guess = stop(ImportedAnchorResolution(evidenceClass: .timestampFallback, localMediaTimeMs: 60_000))
        let set = layer()
        XCTAssertEqual(ImportedPodcastPlacementPolicy.podcastLayerRecords(layers: [set]) { _ in [guess] }.count, 0)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stop-reset-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
        _ = try store.importCommentaryLayer(set, interjections: [guess])
        try store.invalidateImportedPodcastPlacements(itemId: "item", editionSHA256: "audio-digest")
        XCTAssertEqual(try store.loadImportedCommentaryInterjections(layerId: "l").first?.resolution, guess.resolution)
    }

    private func layer(packageId: String = "ai-stops:x", enabled: Bool = true) -> ImportedCommentaryLayer {
        ImportedCommentaryLayer(
            id: "l", itemId: "item", packageDigest: ImportedCommentaryLayer.stopLayerDigestPrefix(.ai) + "x",
            packageId: packageId, itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode"), displayLabel: "Claude",
            importedAt: Date(timeIntervalSince1970: 0), integrityStatus: .integrityCheckedUnsigned,
            sourceResolutionStatus: .resolved, isEnabled: enabled)
    }

    private func stop(_ resolution: ImportedAnchorResolution) -> ImportedCommentaryInterjection {
        ImportedCommentaryInterjection(
            id: "l:stop-1", layerId: "l", packageScopedId: "stop-1", createdAt: Date(timeIntervalSince1970: 0),
            anchorEvidence: PortableAnchorEvidence(anchorType: .text, exactText: quote, mediaTimeMs: 60_000),
            approvedTranscript: "note", audioPath: nil, resolution: resolution)
    }
}
