import Foundation
@testable import SessionKit
import SessionKitPersistence
import SessionKitSharing
import XCTest

/// #7242: a friend's Margins made at one place played in an order each phone picked for itself, because the only things
/// left to break the tie were a whole-second export time and random local ids.
///
/// Real packets: the builder writes each one, the archive writes and reads it back, and the importer saves it into a
/// real SQLite Library. The order is read the way the app reads it: the review and Play all, the prompts during the
/// episode (and the crossing), and the Margins list.
final class SharedMarginPacketOrderPacketTests: XCTestCase {
    private var root: URL!
    private let createdAt = Date(timeIntervalSince1970: 1_777_000_000)
    private var imports = 0

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PacketOrder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testEveryLibraryPlaysSamePlaceMarginsInThePacketsRecordOrder() throws {
        let words = (1...6).map { "part \($0) of 6" }
        let packet = try self.packet("order", words.map { Spec($0, atMs: 600_000) })
        for _ in 0..<6 {
            let store = try library()
            try send(packet, into: store)
            let orders = try heard(store)
            XCTAssertEqual(orders.review, words, "the review and Play all")
            XCTAssertEqual(orders.prompts, words, "during the episode")
            XCTAssertEqual(orders.crossed, words, "as playback reaches them")
            XCTAssertEqual(orders.list, words, "the Margins list")
            XCTAssertEqual(orders.cantPlay, words, "the review when the episode can't play")
            XCTAssertEqual(orders.shared, words, "the Margins tab's Shared list")
            XCTAssertEqual(orders.now, words, "Now's Margins")
        }
    }

    /// Readers that break a tie on place by id: Skim, the playback bar's stacked marks and the passage's diamond.
    func testIdTieBreaksFollowThePacketsRecordOrder() throws {
        let words = (1...6).map { "part \($0) of 6" }
        let packet = try self.packet("ties", words.map { Spec($0, atMs: 600_000) })
        for _ in 0..<6 {
            let store = try library()
            try send(packet, into: store)
            let layers = try store.loadImportedCommentaryLayers(itemId: "episode")
            let records = try layers.flatMap { try store.loadImportedCommentaryInterjections(layerId: $0.id) }
            let shuffled = records.shuffled()
            let byId = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.approvedTranscript) })

            let skim = SkimStops(chapters: [], margins: shuffled.compactMap { SkimStop.margin($0, unit: .milliseconds) })
            XCTAssertEqual(skim.stops.compactMap { byId[$0.id] }, words, "Skim")

            // Margins with no voice tie into one silent stop: the packet's first.
            let silenced = SkimStopRouting.stops(
                textChapters: [], mediaChapters: [], ownMargins: [], sharedMargins: [],
                silentSharedMargins: shuffled.map { record in
                    var quiet = record
                    quiet.listenerReadAloud = false
                    return quiet
                }, unit: .milliseconds)
            XCTAssertEqual(silenced.stops.compactMap { byId[$0.id] }, ["part 1 of 6"], "the silent stop")

            let marks = shuffled.compactMap { record in
                var placed = record
                placed.resolution = ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: 600_000)
                return PlaybackBarLayout.Mark.media(placed, durationSeconds: 1_200)
            }
            let stack = PlaybackBarLayout.stacks(marks: marks, length: 1_200, width: 300)
            XCTAssertEqual(stack.flatMap(\.members).compactMap { byId[$0.id] }, words, "the playback bar")

            let prompts = SharedMarginPrompts.prompts(
                layers: layers, recordsByLayerID: Dictionary(grouping: shuffled, by: \.layerId), announcedIDs: [],
                includeAnnounced: true)
            let starts = PodcastTranscriptFollow.SegmentStarts(characters: [0], milliseconds: [0])
            let margins = prompts.shuffled().compactMap { PlaybackLivePassage.Margin(prompt: $0, itemID: "episode", starts: starts) }
            let diamond = try XCTUnwrap(PlaybackLivePassage.diamonds(for: margins).first)
            XCTAssertEqual(diamond.count, 6)
            XCTAssertEqual(diamond.announcementIDs.compactMap { byId[$0] }, words, "the passage's diamond")
        }
    }

    /// The export stamps each record as it goes, so a packet can straddle a second; record order still holds.
    func testRecordOrderHoldsOverTheRecordsWholeSecondStamps() throws {
        let store = try library()
        try send(packet("stamps", [
            Spec("first", atMs: 600_000, stamp: 2), Spec("second", atMs: 600_000, stamp: 1), Spec("third", atMs: 600_000, stamp: 0),
        ]), into: store)
        let orders = try heard(store)
        for order in [orders.review, orders.prompts, orders.crossed, orders.list, orders.cantPlay, orders.shared, orders.now] {
            XCTAssertEqual(order, ["first", "second", "third"])
        }
    }

    func testMarginsAtDifferentPlacesStillPlayByPlace() throws {
        let store = try library()
        try send(packet("places", [
            Spec("late", atMs: 900_000), Spec("early one", atMs: 100_000), Spec("middle", atMs: 500_000),
            Spec("early two", atMs: 100_000),
        ]), into: store)
        let orders = try heard(store)
        for order in [orders.review, orders.prompts, orders.list] {
            XCTAssertEqual(order, ["early one", "early two", "middle", "late"])
        }
    }

    /// Two packets from one sender at one place are interleaved by their stamps, as before; only Margins of one packet
    /// change places among themselves.
    func testTwoPacketsAtOnePlaceKeepTheirOrderBetweenEachOther() throws {
        let store = try library()
        try send(packet("later", [Spec("later one", atMs: 600_000, stamp: 100), Spec("later two", atMs: 600_000, stamp: 100)]), into: store)
        try send(packet("earlier", [Spec("earlier one", atMs: 600_000), Spec("earlier two", atMs: 600_000)]), into: store)
        XCTAssertEqual(try heard(store).review, ["earlier one", "earlier two", "later one", "later two"])
        XCTAssertEqual(try heard(store).list, ["earlier one", "earlier two", "later one", "later two"])
    }

    func testRecordNumbersCompareAsNumbers() {
        func record(_ scopedId: String) -> ImportedCommentaryInterjection {
            ImportedCommentaryInterjection(
                id: scopedId, layerId: "layer", packageScopedId: scopedId, createdAt: createdAt,
                anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 0), approvedTranscript: "",
                audioPath: nil, audioDurationMs: nil, podcastAnchorEvidence: nil,
                resolution: ImportedAnchorResolution(evidenceClass: .unresolved))
        }
        let sorted = ["margin-10", "margin-2", "margin-0003", "margin-1"].map(record).sorted(by: SharedMarginPacketOrder.precedes)
        XCTAssertEqual(sorted.map(\.packageScopedId), ["margin-1", "margin-2", "margin-0003", "margin-10"])
    }

    // MARK: Helpers

    private struct Spec {
        let words: String
        let atMs: Int
        let stamp: TimeInterval
        init(_ words: String, atMs: Int, stamp: TimeInterval = 0) {
            self.words = words
            self.atMs = atMs
            self.stamp = stamp
        }
    }

    private func packet(_ name: String, _ specs: [Spec]) throws -> URL {
        let selections = specs.enumerated().map { index, spec in
            ReviewedInterjectionSelection(
                packageScopedId: String(format: "margin-%04d", index + 1),
                revision: InterjectionShareRevision(
                    id: "share-revision-\(name)-\(index)", interjectionId: "ij-\(index + 1)", itemId: "episode",
                    sessionId: "session-\(name)",
                    // A few ms apart, as the app stamps them; the packet keeps whole seconds.
                    createdAt: createdAt.addingTimeInterval(spec.stamp + 0.1 + Double(index) * 0.004),
                    approvedTranscript: spec.words, anchorBefore: "", anchorAfter: "", status: .senderApproved
                ),
                anchor: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: spec.atMs),
                representation: .textOnly
            )
        }
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: "package-\(name)", createdAt: createdAt,
            item: SharedItemIdentity(itemType: .podcast, canonicalURL: "https://podcasts.example.com/episode", title: "Episode"),
            itemTransportSelection: .reference, selections: selections, senderDisplayLabel: "Ada"
        )
        let url = root.appendingPathComponent("\(name).spokenmargins")
        _ = try SpokenMarginsPackageArchive.write(prepared, to: url)
        return url
    }

    private func library() throws -> SQLiteSessionStore {
        try SQLiteSessionStore(path: root.appendingPathComponent("\(UUID().uuidString).sqlite").path)
    }

    private func send(_ url: URL, into store: SQLiteSessionStore) throws {
        imports += 1
        let contents = try SpokenMarginsPackageArchive.read(
            from: url, extractingAssetsTo: root.appendingPathComponent("import-\(imports)", isDirectory: true))
        _ = try SpokenMarginsPackageImporter.importPackage(contents, itemId: "episode", importedAt: createdAt, repository: store)
    }

    private func heard(_ store: SQLiteSessionStore) throws -> (
        review: [String], prompts: [String], crossed: [String], list: [String], cantPlay: [String], shared: [String], now: [String]
    ) {
        let layers = try store.loadImportedCommentaryLayers(itemId: "episode")
        let records = Dictionary(uniqueKeysWithValues: try layers.map {
            ($0.id, try store.loadImportedCommentaryInterjections(layerId: $0.id))
        })
        let review = SharedMarginReview.entries(layers: layers, records: records).map(\.interjection.approvedTranscript)
        let prompts = SharedMarginPrompts.prompts(layers: layers, recordsByLayerID: records, announcedIDs: [], includeAnnounced: true)
        var before = SessionSnapshot(), after = SessionSnapshot()
        before.currentMediaTimeMs = 0
        after.currentMediaTimeMs = 1_000_000
        let crossed = SharedMarginPrompts.crossed(prompts: prompts, previous: before, current: after)
        let list = MarginThreadPresentation.rows(
            itemId: "episode", localMargins: [], layers: layers, importedMargins: records.values.flatMap { $0 }
        ).map(\.text)
        let cantPlay = SharedMarginReview.entriesWithoutEpisode(layers: layers, records: records, asking: true)
            .map(\.interjection.approvedTranscript)
        let byId = Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0) })
        let entries = records.values.flatMap { $0 }.shuffled().compactMap { record in
            byId[record.layerId].map { MarginCollection.SharedEntry(interjection: record, layer: $0, itemTitle: "Episode") }
        }
        let shared = SharedMarginGroups.playOrder(entries).map(\.interjection.approvedTranscript)
        let candidates = entries.compactMap { PlaybackNowMargins.Margin(shared: $0.interjection, layer: $0.layer, itemID: "episode") }
        let words = Dictionary(uniqueKeysWithValues: entries.map { ("shared::\($0.layer.id)::\($0.interjection.id)", $0.interjection.approvedTranscript) })
        let now = PlaybackNowMargins.rows(playhead: 0, margins: candidates, limit: candidates.count).compactMap { words[$0.id] }
        return (review, prompts.map(\.interjection.approvedTranscript), crossed.map(\.interjection.approvedTranscript), list,
                cantPlay, shared, now)
    }
}
