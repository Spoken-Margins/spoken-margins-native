import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing
import XCTest

/// Listening for an "About here" link-list stop after the listener goes to it (#6505).
final class StopHearingTests: XCTestCase {
    private let quote = "the case for a fast takeoff rests almost entirely on one assumption"

    func testAHeardStopStaysAboutHereAtItsNewTime() {
        for inLocalCopy in [true, false] {
            let heard = StopHearing.resolution(startMs: 90_000, inLocalCopy: inLocalCopy)
            XCTAssertEqual(StopLayerPlan.placement(heard), .placedAt(ms: 90_000), "local \(inLocalCopy)")
            XCTAssertTrue(heard.isApproximatePlacement, "a podcast stop is never made exact (link-list rule 9)")
        }
    }

    func testOnlyAStopStillPlacedByAGuessIsListenedFor() {
        let guess = ImportedAnchorResolution(evidenceClass: .timestampFallback, localMediaTimeMs: 60_000)
        XCTAssertEqual(
            StopHearing.request(for: stop(guess), in: layer(), hasLocalCopy: false),
            StopHearing.Request(quote: quote, estimateMs: 60_000))
        let byTranscript = ImportedAnchorResolution(evidenceClass: .mapInterpolated, localMediaTimeMs: 60_000)
        XCTAssertNotNil(StopHearing.request(for: stop(byTranscript), in: layer(), hasLocalCopy: false))
        // Heard in a stream: again only once there is a downloaded copy. Heard in a file: never again.
        let streamed = StopHearing.resolution(startMs: 90_000, inLocalCopy: false)
        XCTAssertNil(StopHearing.request(for: stop(streamed), in: layer(), hasLocalCopy: false))
        XCTAssertNotNil(StopHearing.request(for: stop(streamed), in: layer(), hasLocalCopy: true))
        let filed = StopHearing.resolution(startMs: 90_000, inLocalCopy: true)
        XCTAssertNil(StopHearing.request(for: stop(filed), in: layer(), hasLocalCopy: true))
        // A passage in text, an unplaced stop, a set the listener turned off, and the doors that listen by themselves.
        let text = ImportedAnchorResolution(evidenceClass: .mapInterpolated, localStartChar: 4, localMediaTimeMs: 60_000)
        XCTAssertNil(StopHearing.request(for: stop(text), in: layer(), hasLocalCopy: true))
        XCTAssertNil(StopHearing.request(
            for: stop(ImportedAnchorResolution(evidenceClass: .unresolved)), in: layer(), hasLocalCopy: true))
        XCTAssertNil(StopHearing.request(for: stop(guess), in: layer(enabled: false), hasLocalCopy: true))
        XCTAssertNil(StopHearing.request(
            for: stop(guess), in: layer(packageId: PodcastTasterStops.packageIdPrefix + "a"), hasLocalCopy: true))
        XCTAssertNil(StopHearing.request(
            for: stop(guess), in: layer(packageId: QuoteLinkStops.packageIdPrefix + "a"), hasLocalCopy: true))
    }

    func testTheHeardTimeIsStoredAndATranscriptDoesNotMoveIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stop-hearing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
        let guess = ImportedAnchorResolution(evidenceClass: .timestampFallback, localMediaTimeMs: 60_000)
        _ = try store.importCommentaryLayer(layer(), interjections: [stop(guess)])

        XCTAssertTrue(try StopHearing.moveToHeard(
            startMs: 241_000, inLocalCopy: true, stopId: "l:stop-1", layerId: "l", store: store))
        let saved = try XCTUnwrap(store.loadImportedCommentaryInterjections(layerId: "l").first)
        XCTAssertEqual(saved.resolution, StopHearing.resolution(startMs: 241_000, inLocalCopy: true))

        let text = StopLayerPlan.ItemText(
            id: "item", title: "Episode", text: quote, chapters: [],
            audio: .init(segments: [.init(startChar: 0, endChar: quote.count, startMs: 5_000, endMs: 9_000)],
                         chapters: [], durationMs: 600_000))
        let placed = StopLayerPlan.placePending(layer: layer(), records: [saved], item: text)
        XCTAssertEqual(placed.stops.first?.resolution, saved.resolution)
        XCTAssertEqual(placed.layer.sourceResolutionStatus, ImportedSourceResolutionStatus.resolved)

        XCTAssertFalse(try StopHearing.moveToHeard(
            startMs: 1, inLocalCopy: true, stopId: "l:stop-1", layerId: "l", store: store), "already heard in the file")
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
            startMs: 241_000, inLocalCopy: true, stopId: "l:stop-1", layerId: "l", store: store))
        XCTAssertTrue(try StopHearing.moveToHeard(
            startMs: 180_000, inLocalCopy: true, stopId: "l:stop-1", layerId: "l", store: store))
    }

    func testAPodcastPlacementPassLeavesAHeardStopAlone() throws {
        let guess = ImportedAnchorResolution(evidenceClass: .timestampFallback, localMediaTimeMs: 60_000)
        let heard = stop(StopHearing.resolution(startMs: 90_000, inLocalCopy: false))
        let set = layer()
        XCTAssertEqual(ImportedPodcastPlacementPolicy.podcastLayerRecords(layers: [set]) { _ in [self.stop(guess)] }.count, 1)
        XCTAssertEqual(ImportedPodcastPlacementPolicy.podcastLayerRecords(layers: [set]) { _ in [heard] }.count, 0)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stop-reset-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try SQLiteSessionStore(path: folder.appendingPathComponent("library.sqlite").path)
        _ = try store.importCommentaryLayer(set, interjections: [heard])
        try store.invalidateImportedPodcastPlacements(itemId: "item", editionSHA256: "audio-digest")
        XCTAssertEqual(try store.loadImportedCommentaryInterjections(layerId: "l").first?.resolution, heard.resolution)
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
