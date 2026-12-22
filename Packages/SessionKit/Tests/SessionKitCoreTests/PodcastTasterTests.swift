import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitPersistence

/// Episode tasters (#6491): the quote placed in the episode's own published transcript, the stop's place and kind, and
/// the stop set the player's Skim and pinned card read.
final class PodcastTasterTests: XCTestCase {
    // Excerpts of the real published transcripts the catalog's tasters use (fetched 2026-12-19 from each feed's
    // podcast:transcript), in the hosts' own formats: Buzzsprout's VTT with SPEAKER voices, Omny's with no hour padding.
    static let techWontSaveUsVTT = """
    WEBVTT

    00:42:45.840 --> 00:42:50.320
    <v SPEAKER_00>Or that's tracked by algorithms run by shipping companies, etc.

    00:42:50.960 --> 00:42:56.880
    <v SPEAKER_00>What I didn't realize, I kind of knew that stuff going into it, but I didn't realise how much control that had taken away from people actually in the system.

    00:42:57.199 --> 00:43:02.559
    <v SPEAKER_00>So I like one day I was sat on the bridge of this ship talking to the captain.

    00:43:02.639 --> 00:43:12.400
    <v SPEAKER_00>I think we were interviewing him for some films we were shooting, and there was a beeping sound, and he was like, hang on a second, I've got to open this uh email, I need to take this email.
    """

    static let cautionaryTalesVTT = """
    WEBVTT

    0:28:17.100 --> 0:28:22.890
    <v Speaker 1>she did. But that's not quite the end of the story.

    0:28:24.270 --> 0:28:27.690
    <v Speaker 1>Let's go back to that crucial moment when Vice Admiral

    0:28:27.770 --> 0:28:31.690
    <v Speaker 1>Fleming and Captain Surfering Hansen stood in front of the

    0:28:31.730 --> 0:28:35.360
    <v Speaker 1>palace watching 30 sailors run back and forth on the

    0:28:35.420 --> 0:28:39.960
    <v Speaker 1>deck of Vossa. Both of them could see immediately that
    """

    static func timeline(_ vtt: String) throws -> TranscriptTimeline {
        let link = SourceTranscriptLink(url: "https://transcripts.example.com/episode.vtt", type: "text/vtt")
        return try XCTUnwrap(SourceTranscriptParsing.transcriptTimeline(from: Data(vtt.utf8), link: link, itemId: "item", durationMs: nil))
    }

    static func timeline(_ cues: [(Int, Int, String)]) -> TranscriptTimeline {
        TranscriptTimeline(segments: cues.enumerated().map { index, cue in
            MediaTimelineSegment(id: "s\(index)", startMs: cue.0, endMs: cue.1, text: cue.2)
        }, chapters: [])
    }

    // MARK: Placing the quote

    func testTheCatalogQuotesArePlacedInTheRealTranscriptsAtTheirCue() throws {
        let tech = "So I like one day I was sat on the bridge of this ship talking to the captain. I think we were interviewing him for some films we were shooting"
        XCTAssertEqual(PodcastTasterPlacement.startMs(of: tech, in: try Self.timeline(Self.techWontSaveUsVTT)), 2_577_199)
        let vasa = "Let's go back to that crucial moment when Vice Admiral Fleming and Captain Surfering Hansen stood in front of the palace watching 30 sailors run back and forth on the deck of Vossa."
        XCTAssertEqual(PodcastTasterPlacement.startMs(of: vasa, in: try Self.timeline(Self.cautionaryTalesVTT)), 1_704_270)
    }

    func testNeighbouringInputsOfAQuote() throws {
        let cues = Self.timeline([
            (0, 4_000, "An opening line that has nothing to do with it."),
            (10_000, 14_000, "Let’s go back to that crucial moment when Vice Admiral"),
            (14_000, 18_000, "Fleming stood watching the sailors run."),
        ])
        let at = 10_000
        let rows: [(String, String, Int?)] = [
            ("as said", "Let's go back to that crucial moment when Vice Admiral Fleming stood", at),
            ("curly vs straight apostrophe", "Let’s go back to that crucial moment when Vice Admiral Fleming stood", at),
            ("left single quote as apostrophe", "Let‘s go back to that crucial moment when Vice Admiral Fleming stood", at),
            ("modifier letter apostrophe", "Letʼs go back to that crucial moment when Vice Admiral Fleming stood", at),
            ("case and spaces", "  LET'S GO BACK   to that crucial moment when vice admiral fleming stood ", at),
            ("accents", "Lét's gò back to that crucial moment when Vice Admiral Fleming stood", at),
            ("punctuation", "Let's go back -- to that crucial moment, when Vice Admiral... Fleming stood", at),
            ("one word differs (a transcript's spelling)", "Let's go back to that critical moment when Vice Admiral Fleming stood", at),
            ("two words differ", "Let's come back to that critical moment when Vice Admiral Fleming stood", nil),
            ("across a cue boundary, starting mid-cue", "Vice Admiral Fleming stood watching the sailors run", 10_000 + 4_000 * 8 / 10),
            ("too short", "crucial moment when", nil),
            ("empty", "", nil),
            ("not there", "Something nobody said in this episode at all, not even close to it", nil),
            ("very long", "Let's go back to that crucial moment when Vice Admiral Fleming stood " + String(repeating: "and more words ", count: 200), at),
        ]
        for (why, quote, expected) in rows {
            XCTAssertEqual(PodcastTasterPlacement.startMs(of: quote, in: cues), expected, why)
        }
    }

    func testEveryApostropheJoinsItsWord() {
        for apostrophe in ["'", "\u{2019}", "\u{2018}", "\u{02BC}"] {
            XCTAssertEqual(PodcastTasterPlacement.tokens("Vasa\(apostrophe)s don\(apostrophe)t"), ["vasas", "dont"], apostrophe)
        }
    }

    func testAQuoteSaidTwiceFarApartIsNotPlaced() {
        let line = "the one thing everyone forgets about the ship and its ballast"
        let twice = Self.timeline([(0, 5_000, line), (60_000, 65_000, "in between"), (120_000, 125_000, line)])
        XCTAssertNil(PodcastTasterPlacement.startMs(of: line, in: twice))
        let close = Self.timeline([(0, 5_000, line), (6_000, 11_000, line)])
        XCTAssertEqual(PodcastTasterPlacement.startMs(of: line, in: close), 0, "a repeat within seconds is one place")
    }

    func testAnEmptyTranscriptPlacesNothing() {
        XCTAssertNil(PodcastTasterPlacement.startMs(of: "a quote with more than six words in it", in: Self.timeline([])))
    }

    // MARK: The stop's place

    func testExactWhereTheHostServesOneFileAboutHereWhereAdsMoveIt() {
        let exact = PodcastTasterPlacement.resolution(transcriptMs: 2_577_199, adsShiftTimes: false, durationMs: 4_239_000, startPercent: 61)
        XCTAssertEqual(exact.evidenceClass, .transcriptVerified)
        XCTAssertEqual(exact.localMediaTimeMs, 2_577_199)
        let ads = PodcastTasterPlacement.resolution(transcriptMs: 720_490, adsShiftTimes: true, durationMs: 2_990_000, startPercent: 24)
        XCTAssertEqual(ads.evidenceClass, .timestampFallback)
        XCTAssertEqual(ads.localMediaTimeMs, 720_490, "ads only push the passage later: start at the transcript's time")
    }

    func testNoPlaceInTheTranscriptFallsBackToThePercent() {
        let guess = PodcastTasterPlacement.resolution(transcriptMs: nil, adsShiftTimes: false, durationMs: 600_000, startPercent: 53)
        XCTAssertEqual(guess.evidenceClass, .timestampFallback)
        XCTAssertEqual(guess.localMediaTimeMs, 318_000)
        XCTAssertEqual(PodcastTasterPlacement.resolution(transcriptMs: nil, adsShiftTimes: false, durationMs: 600_000, startPercent: 140).localMediaTimeMs, 600_000)
        let nothing = PodcastTasterPlacement.resolution(transcriptMs: nil, adsShiftTimes: true, durationMs: nil, startPercent: 53)
        XCTAssertEqual(nothing.evidenceClass, .unresolved)
        XCTAssertNil(nothing.localMediaTimeMs)
    }

    // MARK: The stop set

    static let taster = SourceCatalogTaster(
        url: "https://www.buzzsprout.com/1004689/episodes/20244999", title: "Why the Internet Feels Like It’s Falling Apart",
        source: "Tech Won't Save Us", quote: "So I like one day I was sat on the bridge of this ship talking to the captain.",
        note: "A container ship's captain slows his vessel on an email and can't say why.", minutes: 71, startPercent: 61,
        episode: SourceCatalogTasterEpisode(feedURL: "https://feeds.buzzsprout.com/1004689.rss", guid: "Buzzsprout-20244999"))

    static let identity = SharedItemIdentity(
        itemType: .podcast, canonicalURL: "https://feeds.buzzsprout.com/1004689.rss", title: "Why the Internet Feels Like It’s Falling Apart")

    func testATappedAgainTasterMovesOnlyToABetterPlace() {
        let exact = PodcastTasterPlacement.resolution(transcriptMs: 60_000, adsShiftTimes: false, durationMs: nil, startPercent: 50)
        let aboutHere = PodcastTasterPlacement.resolution(transcriptMs: 60_000, adsShiftTimes: true, durationMs: nil, startPercent: 50)
        let guess = PodcastTasterPlacement.resolution(transcriptMs: nil, adsShiftTimes: false, durationMs: 600_000, startPercent: 50)
        let none = PodcastTasterPlacement.resolution(transcriptMs: nil, adsShiftTimes: false, durationMs: nil, startPercent: 50)
        XCTAssertTrue(PodcastTasterPlacement.improves(exact, on: guess))
        XCTAssertTrue(PodcastTasterPlacement.improves(exact, on: aboutHere))
        XCTAssertTrue(PodcastTasterPlacement.improves(guess, on: none))
        XCTAssertFalse(PodcastTasterPlacement.improves(guess, on: exact), "a transcript that fails later keeps the good place")
        XCTAssertFalse(PodcastTasterPlacement.improves(none, on: guess))
        XCTAssertFalse(PodcastTasterPlacement.improves(exact, on: exact))
    }

    // MARK: Heard in the listener's copy (#6608)

    private func storedTaster(adsShiftTimes: Bool) throws -> (store: SQLiteSessionStore, layerId: String) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appending(path: "store.sqlite").path)
        let resolution = PodcastTasterPlacement.resolution(
            transcriptMs: 720_000, adsShiftTimes: adsShiftTimes, durationMs: nil, startPercent: 24)
        let made = PodcastTasterStops.records(
            itemId: "item", identity: Self.identity, taster: Self.taster, resolution: resolution, layerId: "stops-1", now: Date(timeIntervalSince1970: 0))
        _ = try store.importCommentaryLayer(made.layer, interjections: made.stops)
        return (store, made.layer.id)
    }

    func testAHeardQuoteMovesAnAboutHereStopToAnExactOneOnce() throws {
        let (store, layerId) = try storedTaster(adsShiftTimes: true)
        XCTAssertTrue(try PodcastTasterStops.awaitsHearing(itemId: "item", taster: Self.taster, store: store))
        XCTAssertTrue(try PodcastTasterStops.moveToHeard(startMs: 812_000, itemId: "item", taster: Self.taster, store: store))
        let stop = try XCTUnwrap(try store.loadImportedCommentaryInterjections(layerId: layerId).first)
        let place = try XCTUnwrap(SharedMarginPlaybackPosition(stop))
        XCTAssertEqual(place.mediaTimeMs, 812_000)
        XCTAssertFalse(place.isApproximate)
        XCTAssertFalse(try PodcastTasterStops.awaitsHearing(itemId: "item", taster: Self.taster, store: store), "nothing left to listen for")
        XCTAssertFalse(try PodcastTasterStops.moveToHeard(startMs: 900_000, itemId: "item", taster: Self.taster, store: store))
    }

    func testAnExactStopIsNeverListenedFor() throws {
        let (store, _) = try storedTaster(adsShiftTimes: false)
        XCTAssertFalse(try PodcastTasterStops.awaitsHearing(itemId: "item", taster: Self.taster, store: store))
    }

    func testAStopRemovedWhileThePhoneListenedStaysRemoved() throws {
        let (store, layerId) = try storedTaster(adsShiftTimes: true)
        var layer = try XCTUnwrap(try store.loadImportedCommentaryLayer(id: layerId))
        layer.deletedAt = Date(timeIntervalSince1970: 1)
        try store.saveImportedCommentaryLayer(layer)
        XCTAssertFalse(try PodcastTasterStops.awaitsHearing(itemId: "item", taster: Self.taster, store: store))
        XCTAssertFalse(try PodcastTasterStops.moveToHeard(startMs: 812_000, itemId: "item", taster: Self.taster, store: store))
        XCTAssertFalse(try XCTUnwrap(try store.loadImportedCommentaryLayer(id: layerId)).isLiveStopLayer)
    }

    func testTheStopIsASilentTimePlacedAIStopThePlayerCanLandOn() throws {
        for (resolution, approximate) in [
            (PodcastTasterPlacement.resolution(transcriptMs: 2_577_199, adsShiftTimes: false, durationMs: nil, startPercent: 61), false),
            (PodcastTasterPlacement.resolution(transcriptMs: 2_577_199, adsShiftTimes: true, durationMs: nil, startPercent: 61), true),
        ] {
            let made = PodcastTasterStops.records(
                itemId: "item", identity: Self.identity, taster: Self.taster, resolution: resolution, layerId: "stops-1", now: Date(timeIntervalSince1970: 0))
            XCTAssertTrue(made.layer.isStopLayer)
            XCTAssertEqual(made.layer.stopMaker, .ai)
            XCTAssertTrue(PodcastTasterStops.isTimePlaced(made.layer))
            XCTAssertEqual(made.layer.sourceResolutionStatus, .resolved)
            let stop = try XCTUnwrap(made.stops.first)
            XCTAssertEqual(made.stops.count, 1)
            XCTAssertEqual(stop.approvedTranscript, Self.taster.note, "the landing finds its stop by the note")
            XCTAssertEqual(stop.senderReadAloud, false)
            let place = try XCTUnwrap(SharedMarginPlaybackPosition(stop))
            XCTAssertEqual(place.mediaTimeMs, 2_577_199)
            XCTAssertEqual(place.isApproximate, approximate, "\"about here\" exactly when ads can move it")
            XCTAssertEqual(SkimStop.silentMargin(stop, unit: .milliseconds)?.position, 2_577_199)
        }
    }

    func testTheSameTasterOnTheSameItemIsOneSet() {
        let one = PodcastTasterStops.digest(itemId: "item", taster: Self.taster)
        XCTAssertEqual(one, PodcastTasterStops.digest(itemId: "item", taster: Self.taster))
        XCTAssertNotEqual(one, PodcastTasterStops.digest(itemId: "other", taster: Self.taster))
        var edited = Self.taster
        edited.note = "Another note."
        XCTAssertNotEqual(one, PodcastTasterStops.digest(itemId: "item", taster: edited))
        XCTAssertTrue(one.hasPrefix(ImportedCommentaryLayer.stopLayerDigestPrefix(.ai)))
    }

    /// The review's blocker: a new edition of the episode file reset every podcast layer's placements, and the
    /// placement pass then looked for sender words the taster never had, so the stop lost its time.
    func testANewEditionAndThePlacementPassLeaveTheTastersStopWhereItIs() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteSessionStore(path: root.appending(path: "store.sqlite").path)
        let resolution = PodcastTasterPlacement.resolution(transcriptMs: 2_577_199, adsShiftTimes: false, durationMs: nil, startPercent: 61)
        let made = PodcastTasterStops.records(
            itemId: "item", identity: Self.identity, taster: Self.taster, resolution: resolution, layerId: "stops-1", now: Date(timeIntervalSince1970: 0))
        try store.saveImportedCommentaryLayer(made.layer)
        for stop in made.stops { try store.saveImportedCommentaryInterjection(stop) }
        XCTAssertFalse(made.layer.awaitsPlacementPass, "no pass will come, so it must not show as being placed")

        try store.invalidateImportedPodcastPlacements(itemId: "item", editionSHA256: "a-new-edition")

        let layers = try store.loadImportedCommentaryLayers(itemId: "item")
        let layer = try XCTUnwrap(layers.first)
        XCTAssertEqual(layer.sourceResolutionStatus, .resolved)
        let stop = try XCTUnwrap(store.loadImportedCommentaryInterjections(layerId: layer.id).first)
        XCTAssertEqual(stop.resolution, resolution)
        let work = ImportedPodcastPlacementPolicy.podcastLayerRecords(layers: layers) {
            try? store.loadImportedCommentaryInterjections(layerId: $0.id)
        }
        XCTAssertTrue(work.isEmpty, "the placement pass never works on a taster's stop")
    }
}
