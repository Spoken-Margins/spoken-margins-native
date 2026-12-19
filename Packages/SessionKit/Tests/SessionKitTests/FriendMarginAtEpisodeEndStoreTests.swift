import Foundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence
import SessionKitSharing
import SessionKitTestInputs
import XCTest

/// #5701, the store half: a web packet whose one voice Margin sits at exactly the episode's length (13:49.640 of a
/// 13:49.640 episode, as the web writes a Margin made at the very end), imported onto an episode the listener marked
/// complete by hand with the saved place at 13:41 (98%). On the owner's phone the item screen offered only "Continue"
/// and the Library row counted no new Margin, yet playback later played it.
///
/// This walks every SessionKit step the app takes, on a real SQLite Library and a real packet file: the item match
/// (`SharedPacketItemMatcher`, as `lookUpSourceMatch`), the import with the item and its identity (as `commit`), the
/// placement pass with no evidence to find (as `ImportedPodcastPlacementCoordinator`, whose clock-only step skips a
/// sender time at or past the copy's length), then the Library tally, the store's review entries and the item screen's
/// loaded layers. The Margin must be new on every one. (Host replay of the owner's real packet, 2026-12-02: every step
/// keeps it, so the drop on the phone is in the app layer above these calls.)
final class FriendMarginAtEpisodeEndStoreTests: XCTestCase {
    private let durationMs = 829_640
    private let when = Date(timeIntervalSince1970: 1_780_000_000)
    private let episode = SharedItemIdentity(
        itemType: .podcast, canonicalURL: "https://example.com/podcast/episodes/end-margin", title: "End Margin Episode",
        showTitle: "Example Show", episodeGUID: "end-margin-guid", enclosureURL: "https://example.com/podcast/end-margin.mp3",
        publishedAt: "2026-11-30T17:40:42Z", durationMs: 829_640)
    private var root: URL!
    private var store: SQLiteSessionStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FriendMarginAtEpisodeEnd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: root.appendingPathComponent("listener.sqlite").path)
        var item = Item(
            id: "item", title: episode.title, mediaType: "transcript_backed_media", text: nil,
            externalReference: episode.canonicalURL ?? "", status: "ready", externalReferenceType: "url",
            media: ItemMedia(sourceType: .remoteStream, url: episode.enclosureURL ?? "", durationMs: durationMs))
        item.episodeGUID = episode.episodeGUID
        item.showTitle = episode.showTitle
        item.publishedAt = episode.publishedAt
        item.sourceCompletedAt = when // marked complete by hand
        try store.saveItem(item)
        try store.saveSession(Session(
            id: "s", itemId: "item", createdAt: when, updatedAt: when, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: "item",
            position: Position(charOffset: 0, mediaTimeMs: 821_638), completionPercent: 98, playbackRate: 1))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testAVoiceMarginAtTheEpisodesLastMillisecondStaysNewOnAFinishedItem() throws {
        let contents = try importSyntheticWebPacket()
        try assertTheMarginIsNew("after import")

        // The placement pass: a web packet sends no audio evidence, so nothing is found and only the clock step could
        // place it. The sender time equals the copy's length, so that step leaves it unplaced (ImportedPodcastPlacement).
        var layer = try XCTUnwrap(store.loadImportedCommentaryLayer(packageDigest: XCTUnwrap(contents.manifest.contentDigest)))
        let records = try store.loadImportedCommentaryInterjections(layerId: layer.id)
        let queries = records.map {
            PodcastPortableAnchorQuery(
                packageScopedId: $0.packageScopedId, senderMediaTimeMs: $0.anchorEvidence.mediaTimeMs, evidence: [],
                evidenceWasDeclared: !$0.anchorEvidence.machineEvidenceAssetIds.isEmpty)
        }
        let fused = ImportedPodcastPlacement.fuse(queries: queries, records: records, acoustic: [:], recipientTranscript: nil)
        let placed = ImportedPodcastPlacement.apply(
            fused, to: records, layer: &layer, recipientDigest: String(repeating: "e", count: 64), hasTranscript: false,
            recipientDurationMs: durationMs)
        try store.saveImportedCommentaryLayer(layer)
        for record in placed { try store.saveImportedCommentaryInterjection(record) }
        try assertTheMarginIsNew("after placement")
    }

    // MARK: Helpers

    private func importSyntheticWebPacket() throws -> VerifiedSpokenMarginsPackage {
        let voice = try TestInputs.url(.contracts, "fixtures/web-packets/audio/voice-apple.m4a")
        let selection = ReviewedInterjectionSelection(
            packageScopedId: "margin-0001",
            revision: InterjectionShareRevision(
                id: "revision-end", interjectionId: "friend-margin", itemId: "friend-item", sessionId: "friend-session",
                createdAt: when, approvedTranscript: "Voice Margin at 13:49 in the episode", anchorBefore: "", anchorAfter: "",
                status: .senderApproved),
            anchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: durationMs, roughPercent: 100),
            representation: .originalAudio(sourceURL: voice, durationMs: 4_000))
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-end-margin", createdAt: when, item: episode, itemTransportSelection: .reference,
            selections: [selection], senderDisplayLabel: "Sam")
        let url = root.appendingPathComponent("end-margin.spokenmargins")
        _ = try SpokenMarginsPackageArchive.write(prepared, to: url)
        let contents = try SpokenMarginsPackageArchive.read(
            from: url, extractingAssetsTo: root.appendingPathComponent("incoming", isDirectory: true))

        let matched = SharedPacketItemMatcher.matchingItemId(for: contents.manifest.item, among: try store.listItems())
        XCTAssertEqual(matched, "item", "the packet matches the listener's episode")
        let item = try XCTUnwrap(store.loadItem(id: "item"))
        let disposition = try SpokenMarginsPackageImporter.importPackage(
            contents, itemId: matched,
            localItem: SharedPacketItemMatcher.localIdentity(for: item, ownedAudiobookDigest: nil),
            importedAt: when, repository: store)
        guard case .imported = disposition else { XCTFail("not imported: \(disposition)"); return contents }
        return contents
    }

    private func assertTheMarginIsNew(_ stage: String, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(try store.loadSharedMarginTallies()["item"]?.new, 1, "\(stage): the Library row counts it new", file: file, line: line)
        XCTAssertEqual(
            try SharedMarginReview.entries(itemId: "item", in: store).map(\.interjection.packageScopedId), ["margin-0001"],
            "\(stage): the Library tap's review offers it", file: file, line: line)
        let detail = try ItemDetailLoader.load(
            id: "item", store: store, snapshotItemId: "item", snapshotSessionId: "s", placementPasses: SharedMarginPlacementPasses())
        let onScreen = SharedMarginReview.entries(
            layers: detail.importedCommentaryLayers, records: detail.importedCommentaryInterjections,
            durationMs: detail.mediaDurationMs)
        XCTAssertEqual(onScreen.map(\.interjection.packageScopedId), ["margin-0001"], "\(stage): the item screen offers it", file: file, line: line)
        XCTAssertEqual(onScreen.first?.mediaTimeMs, durationMs, "\(stage): at the sender's time, the episode's end", file: file, line: line)
    }
}
