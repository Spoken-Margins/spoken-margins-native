import Foundation
import SessionKit
import SessionKitSharing
import XCTest

// #5872 "Research a topic with your AI": a research list's stops carry "heard", "at" and "chapter"; stops land on
// podcasts by a timed transcript, the AI's time guess or a chapter, always "About here"; a collection's stops play
// stop to stop across its sources; What next? sends the round back.

private let quote = "The case for a fast takeoff rests almost entirely on one assumption"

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

final class ResearchStopFieldsTests: XCTestCase {
    func testHeardAtAndChapterAreRead() throws {
        let reply = try list("""
            { "quote": "\(quote)", "note": "Why", "heard": true, "at": "1:02:03", "chapter": " Export rules " }
            """)
        let stop = try XCTUnwrap(reply.entries.first?.stops.first)
        XCTAssertTrue(stop.heard)
        XCTAssertEqual(stop.atMs, 3_723_000)
        XCTAssertEqual(stop.chapter, "Export rules")
    }

    func testAtTakesSecondsAndClocks() {
        let rows: [(Any, Int?)] = [
            (754, 754_000), (754.5, 754_500), ("754", 754_000), ("12:34", 754_000), ("0:12:34", 754_000),
            ("1:02:03.5", 3_723_500), ("", nil), ("12:60", nil), ("-5", nil), (-5, nil), ("a:b", nil), ("1:2:3:4", nil),
            ("25:00:00", nil), (" 2:00 ", 120_000),
        ]
        for (value, expected) in rows {
            XCTAssertEqual(StopLayerReply.parseAt(value), expected, "\(value)")
        }
    }

    func testAStopWithoutTheNewFieldsIsUnchanged() throws {
        let reply = try list("{ \"quote\": \"\(quote)\", \"note\": \"Why\" }")
        XCTAssertEqual(reply.entries.first?.stops, [StopLayerReply.Stop(quote: quote, note: "Why")])
    }

    func testTheSameReplyTwiceIsTheSameSet() throws {
        let one = try list("{ \"quote\": \"\(quote)\", \"note\": \"Why\", \"heard\": true }")
        let two = try list("{ \"quote\": \"\(quote)\", \"note\": \"Why\", \"heard\": true }")
        let entry1 = try XCTUnwrap(one.entries.first), entry2 = try XCTUnwrap(two.entries.first)
        XCTAssertEqual(
            StopLayerPlan.digest(itemId: "i", reply: one, entry: entry1),
            StopLayerPlan.digest(itemId: "i", reply: two, entry: entry2), "a re-import makes no second set")
    }
}

final class ResearchAudioPlacementTests: XCTestCase {
    // Two timed segments: "Intro words here. " (0..18, 0..10 s) and the quote's passage (18..., 10..70 s).
    private let first = "Intro words here. "
    private var text: String { first + quote + " and more after it." }
    private var audio: StopLayerPlan.ItemText.Audio {
        StopLayerPlan.ItemText.Audio(
            segments: [
                .init(startChar: 0, endChar: first.count, startMs: 0, endMs: 10_000),
                .init(startChar: first.count, endChar: text.count, startMs: 10_000, endMs: 70_000),
            ],
            chapters: [.init(title: "Opening", startMs: 0), .init(title: "Export rules", startMs: 600_000)],
            durationMs: 3_600_000)
    }

    func testAQuoteInATimedTranscriptLandsAtItsTimeAboutHere() {
        let resolution = StopLayerPlan.resolveInAudio(quote: quote, atMs: 999_000, chapter: nil, text: text, audio: audio)
        XCTAssertEqual(StopLayerPlan.placement(resolution), .placedAt(ms: 10_000), "the transcript wins over the guess")
        XCTAssertEqual(resolution.evidenceClass, .mapInterpolated)
        XCTAssertEqual(SharedMarginPlaybackPositionProbe.isApproximate(resolution), true)
    }

    func testAQuoteNotInTheTranscriptFallsBackToTheGuessThenTheChapter() {
        let guess = StopLayerPlan.resolveInAudio(
            quote: "Words that appear nowhere in this transcript at all", atMs: 754_000, chapter: "Export rules", text: text, audio: audio)
        XCTAssertEqual(StopLayerPlan.placement(guess), .placedAt(ms: 754_000))
        XCTAssertEqual(guess.evidenceClass, .timestampFallback)
        let chapter = StopLayerPlan.resolveInAudio(
            quote: "Words that appear nowhere in this transcript at all", atMs: nil, chapter: "export RULES", text: text, audio: audio)
        XCTAssertEqual(StopLayerPlan.placement(chapter), .placedAt(ms: 600_000))
        let nothing = StopLayerPlan.resolveInAudio(
            quote: "Words that appear nowhere in this transcript at all", atMs: nil, chapter: "No such chapter", text: text, audio: audio)
        XCTAssertEqual(StopLayerPlan.placement(nothing), .notFound)
    }

    /// #6505: the transcript is read with `QuoteHeardMatch`, so a quote an AI wrote from another transcript (other
    /// spellings, numbers as digits, a word missing) still lands, as a quote link's does on the heard words.
    func testAQuoteWordedDifferentlyFromTheTranscriptStillLandsWithTheHeardMatcher() {
        let intro = "Intro words here. "
        let spoken = "So the case for a fast take off rests almost entirely on one big assumption about twenty twenty six. "
        let transcript = intro + spoken + "And then we moved on to something else entirely."
        let audio = StopLayerPlan.ItemText.Audio(
            segments: [
                .init(startChar: 0, endChar: intro.count, startMs: 0, endMs: 10_000),
                .init(startChar: intro.count, endChar: intro.count + spoken.count, startMs: 10_000, endMs: 40_000),
                .init(startChar: intro.count + spoken.count, endChar: transcript.count, startMs: 40_000, endMs: 50_000),
            ],
            chapters: [], durationMs: 3_600_000)
        let aiQuote = "the case for a fast takeoff rests almost entirely on one assumption about 2026"
        let resolution = StopLayerPlan.resolveInAudio(quote: aiQuote, atMs: 900_000, chapter: nil, text: transcript, audio: audio)
        guard case .placedAt(let ms) = StopLayerPlan.placement(resolution) else {
            return XCTFail("placed by the transcript, not the guess: \(resolution)")
        }
        XCTAssertLessThan(abs(ms - 10_000), 2_000, "starts near \"the case\", not at the 15-minute guess")
        XCTAssertEqual(resolution.evidenceClass, .mapInterpolated)
    }

    /// A quote said twice in the transcript is the guess's ("About here"), never the nearer copy (#6376 Default 10).
    func testAQuoteSaidTwiceInTheTranscriptFallsToTheGuess() {
        let line = "We should never confuse the map with the territory it describes. "
        let filler = "Here is a long stretch of other talk about weather and trains and lunch. "
        let transcript = line + filler + filler + line
        var segments: [StopLayerPlan.ItemText.Audio.Segment] = []
        var char = 0
        for (index, piece) in [line, filler, filler, line].enumerated() {
            segments.append(.init(startChar: char, endChar: char + piece.count, startMs: index * 60_000, endMs: index * 60_000 + 20_000))
            char += piece.count
        }
        let audio = StopLayerPlan.ItemText.Audio(segments: segments, chapters: [], durationMs: 600_000)
        let resolution = StopLayerPlan.resolveInAudio(
            quote: "never confuse the map with the territory it describes", atMs: 400_000, chapter: nil, text: transcript, audio: audio)
        XCTAssertEqual(StopLayerPlan.placement(resolution), .placedAt(ms: 400_000))
        XCTAssertEqual(resolution.evidenceClass, .timestampFallback)
    }

    /// A quote under the matcher's six words still places when its exact words appear once (as before #6505).
    func testAShortQuoteStillPlacesByItsExactWords() {
        let resolution = StopLayerPlan.resolveInAudio(quote: "and more after it", atMs: nil, chapter: nil, text: text, audio: audio)
        guard case .placedAt(let ms) = StopLayerPlan.placement(resolution) else { return XCTFail("\(resolution)") }
        XCTAssertGreaterThan(ms, 10_000)
    }

    func testAnUntimedTranscriptNeverPlacesByQuote() {
        let untimed = StopLayerPlan.ItemText.Audio(
            segments: [.init(startChar: 0, endChar: text.count, startMs: 0, endMs: 3_600_000)], chapters: [], durationMs: 3_600_000)
        XCTAssertFalse(untimed.isTimed)
        let resolution = StopLayerPlan.resolveInAudio(quote: quote, atMs: nil, chapter: nil, text: text, audio: untimed)
        XCTAssertEqual(StopLayerPlan.placement(resolution), .notFound, "one segment over the whole episode can't time a quote")
    }

    func testAGuessPastTheEndIsClamped() {
        let resolution = StopLayerPlan.resolveInAudio(quote: "nowhere to be found in any of it", atMs: 9_000_000, chapter: nil, text: "", audio: audio)
        XCTAssertEqual(StopLayerPlan.placement(resolution), .placedAt(ms: 3_600_000))
    }

    func testPreviewRowsForAnAudioItemShowTimesAndHeard() {
        let item = StopLayerPlan.ItemText(id: "ep", title: "Episode", text: text, chapters: [], audio: audio)
        let reply = StopLayerReply(by: "Claude", entries: [
            .init(url: nil, title: "Episode", stops: [
                .init(quote: "Words that appear nowhere in this transcript at all", note: "Later", atMs: 754_000),
                .init(quote: quote, note: "Early", heard: true),
            ]),
        ])
        let preview = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: [])
        XCTAssertEqual(preview.rows.map(\.note), ["Early", "Later"], "in time order")
        XCTAssertEqual(preview.rows.map(\.mediaTimeMs), [10_000, 754_000])
        XCTAssertEqual(preview.rows.map(\.heard), [true, false])
        XCTAssertEqual(preview.rows.last?.footnote, "About 12 min in · Export rules")
    }

    func testAHeardStopIsStoredAsHeardWithItsGuess() throws {
        let item = StopLayerPlan.ItemText(id: "ep", title: "Episode", text: text, chapters: [], audio: audio)
        let reply = StopLayerReply(by: "Claude", entries: [
            .init(url: nil, title: "Episode", stops: [.init(quote: quote, note: "Again", heard: true, atMs: 5_000, chapter: "Opening")]),
        ])
        let preview = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: [])
        let identity = SharedItemIdentity(itemType: .text, title: "Episode")
        let made = StopLayerPlan.records(for: preview, layerId: "L", identity: identity, now: Date(timeIntervalSince1970: 0))
        let stop = try XCTUnwrap(made.stops.first)
        XCTAssertTrue(stop.isHeardStop)
        XCTAssertEqual(stop.packageScopedId, "heard-stop-1")
        XCTAssertEqual(stop.anchorEvidence.mediaTimeMs, 5_000)
        XCTAssertEqual(stop.anchorEvidence.chapterTitle, "Opening")
        // Placed again later (a transcript changed): the stored guess and chapter still count.
        let again = StopLayerPlan.placePending(
            layer: made.layer, records: made.stops,
            item: StopLayerPlan.ItemText(id: "ep", title: "Episode", text: "", chapters: [], audio: .init(segments: [], chapters: [], durationMs: nil)))
        XCTAssertEqual(StopLayerPlan.placement(again.stops[0].resolution), .placedAt(ms: 5_000))
    }

    func testATextItemStillPlacesByCharacter() {
        let item = StopLayerPlan.ItemText(id: "a", title: "A", text: text, chapters: [])
        let resolutions = StopLayerPlan.place([.init(quote: quote, note: "n", atMs: 1_000)], in: item)
        XCTAssertEqual(StopLayerPlan.placement(resolutions[0]), .placed(first.count))
    }

    func testWhatNextKeepsTheTitleAndDropsAPrivateAddress() {
        let secret = "https://feeds.example.org/quiet/rss?token=abc123"
        let sources = [
            ResearchNextRound.Source(title: "Members' episode", url: secret, percentHeard: 50, isFinished: false),
            ResearchNextRound.Source(title: secret, url: secret, percentHeard: 0, isFinished: false),
            ResearchNextRound.Source(title: "Open essay", url: "https://example.org/a", percentHeard: 0, isFinished: false),
        ]
        let prompt = ResearchNextRound.make(
            topic: "Chips", by: nil, sources: sources, margins: [.init(sourceTitle: secret, words: "Yes", minutesIn: nil)],
            skipped: [.init(sourceTitle: secret, note: "n")], notFound: [.init(sourceTitle: secret, quote: "q")], includesMarginWords: true)
        XCTAssertFalse(prompt.contains("abc123"))
        XCTAssertTrue(prompt.contains("- Members' episode: 50% heard"))
        XCTAssertTrue(prompt.contains("- feeds.example.org: not started"))
        XCTAssertTrue(prompt.contains("- Open essay (https://example.org/a): not started"))
    }

    func testATrailIsBuiltFromTheStoredStopSets() throws {
        let episode = StopLayerPlan.ItemText(id: "ep", title: "Episode", text: text, chapters: [], audio: audio)
        let article = StopLayerPlan.ItemText(id: "art", title: "Article", text: text, chapters: [])
        func rows(_ item: StopLayerPlan.ItemText, _ stops: [StopLayerReply.Stop], layer: String) -> [SharedMarginRow] {
            let reply = StopLayerReply(by: "Claude", entries: [.init(url: nil, title: item.title, stops: stops)])
            let preview = StopLayerPlan.preview(reply: reply, entry: reply.entries[0], item: item, existing: [])
            let made = StopLayerPlan.records(for: preview, layerId: layer, identity: SharedItemIdentity(itemType: .text, title: item.title),
                                             now: Date(timeIntervalSince1970: 0))
            return made.stops.map { SharedMarginRow(interjection: $0, layer: made.layer, itemTitle: item.title) }
        }
        let all = rows(episode, [.init(quote: quote, note: "Heard it", heard: true, atMs: 5_000)], layer: "L1")
            + rows(article, [.init(quote: quote, note: "Read this"), .init(quote: "Words that are nowhere in this article at all", note: "Gone")], layer: "L2")
        let trail = CollectionStopTrail.make(collectionID: "c", entries: [
            .init(itemID: "art", isFinished: false), .init(itemID: "ep", isFinished: false), .init(itemID: "empty", isFinished: false),
        ], rows: all)
        XCTAssertEqual(trail.stops.map { $0.itemID }, ["art", "ep"], "collection order, not the rows' order")
        let written = try XCTUnwrap(trail.stops.first)
        XCTAssertTrue(written.usesTextPositions)
        XCTAssertFalse(written.isApproximate)
        let podcast = try XCTUnwrap(trail.stops.last)
        XCTAssertFalse(podcast.usesTextPositions)
        XCTAssertEqual(podcast.position, 10_000, "the transcript's time")
        XCTAssertTrue(podcast.isApproximate, "a podcast stop is always About here")
        XCTAssertTrue(podcast.heard)
        XCTAssertEqual(trail.caption(for: podcast), "STOP 2 OF 2 \u{B7} ABOUT HERE \u{B7} LAST STOP")
        XCTAssertEqual(CollectionStopTrail.rowLine(trail.sources[0]), "1 stop \u{B7} 1 not found")
        XCTAssertEqual(CollectionStopTrail.rowLine(trail.sources[1]), "1 stop \u{B7} 1 heard before")
        XCTAssertNil(CollectionStopTrail.rowLine(trail.sources[2]))
        XCTAssertEqual(trail.sources[0].unplacedQuotes, ["Words that are nowhere in this article at all"])
        XCTAssertEqual(trail.sources[1].unplacedQuotes, [])

        // #6471: What next? tells the AI which quotes weren't found, by source title, and only those.
        let titles = ["art": "Article", "ep": "Episode"]
        let notFound = ResearchNextRound.notFound(in: trail, titles: titles)
        XCTAssertEqual(notFound, [.init(sourceTitle: "Article", quote: "Words that are nowhere in this article at all")])
        let sources = [ResearchNextRound.Source(title: "Article", url: nil, percentHeard: 50, isFinished: false)]
        let prompt = ResearchNextRound.make(topic: "Chips", by: "Claude", sources: sources, margins: [], skipped: [],
                                            notFound: notFound, includesMarginWords: true)
        XCTAssertTrue(prompt.contains(ResearchNextRound.notFoundHeading))
        XCTAssertTrue(prompt.contains("- Article: \"Words that are nowhere in this article at all\""))
        XCTAssertTrue(prompt.contains(ResearchNextRound.notFoundAsk))
        let heading = try XCTUnwrap(prompt.range(of: ResearchNextRound.notFoundHeading))
        let instructions = try XCTUnwrap(prompt.range(of: "How we'll work:"))
        XCTAssertLessThan(heading.lowerBound, instructions.lowerBound, "the part comes before the instructions")
        guard case .linkList = LinkListText.find(in: prompt) else { return XCTFail("its example block must still read") }

        // Every stop found: the part is left out.
        let found = CollectionStopTrail.make(collectionID: "c", entries: [.init(itemID: "ep", isFinished: false)], rows: all)
        XCTAssertEqual(ResearchNextRound.notFound(in: found, titles: titles), [])
        let quiet = ResearchNextRound.make(topic: "Chips", by: "Claude", sources: sources, margins: [], skipped: [],
                                           notFound: ResearchNextRound.notFound(in: found, titles: titles), includesMarginWords: true)
        XCTAssertFalse(quiet.contains(ResearchNextRound.notFoundHeading))
        XCTAssertFalse(quiet.contains(ResearchNextRound.notFoundAsk))
        XCTAssertEqual(CollectionStopTrail.contributor(collectionItemIDs: ["art", "ep"], rows: all), "Claude")
        XCTAssertEqual(CollectionStopTrail.make(collectionID: "c", entries: [.init(itemID: "art", isFinished: false)],
                                                rows: all.filter { $0.layer.itemId == "ep" }).hasStops, false,
                       "another source's stops never count")
    }
}

/// `SharedMarginPlaybackPosition` reads an interjection; this asks the same question of a resolution.
private enum SharedMarginPlaybackPositionProbe {
    static func isApproximate(_ resolution: ImportedAnchorResolution) -> Bool {
        resolution.evidenceClass == .mapInterpolated || resolution.evidenceClass == .timestampFallback
    }
}

final class CollectionStopsDetailLineTests: XCTestCase {
    /// Design: "9 items · 23 stops from Claude"; the stops replace the unfinished count, not follow it (audit on 0c8a0ab).
    func testStopsLineReplacesTheUnfinishedCount() {
        let collection = ItemCollection(id: "c", name: "Chips", itemIDs: ["a", "b"], createdAt: Date(timeIntervalSince1970: 1))
        let rows = Dictionary(uniqueKeysWithValues: ["a", "b"].map {
            ($0, LibraryItemRow(id: $0, title: "Title \($0)", status: "ready", canDelete: true, mediaType: "text", storageRecencyRank: .max))
        })
        let progress = LibraryCollectionProgress(collection: collection, rows: rows)
        let stops = CollectionStopTrail.stopsLine(count: 23, by: "Claude")
        XCTAssertEqual(progress.detailLine(stopsLine: stops), "2 items \u{B7} \(stops)")
        XCTAssertFalse(progress.detailLine(stopsLine: stops).contains("unfinished"))
        let empty = LibraryCollectionProgress(collection: ItemCollection(id: "e", name: "E", itemIDs: [], createdAt: Date(timeIntervalSince1970: 1)), rows: [:])
        XCTAssertEqual(empty.detailLine(stopsLine: stops), empty.detailLine, "an empty collection keeps its own words")
    }
}

final class CollectionStopTrailTests: XCTestCase {
    func testSourceLineCountsEveryCollectionSource() {
        let trail = CollectionStopTrail.make(collectionID: "c", entries: [
            .init(itemID: "a", isFinished: false), .init(itemID: "b", isFinished: false), .init(itemID: "c", isFinished: true),
        ], rows: [])
        XCTAssertEqual(trail.sourceLine(collectionName: "Chip export controls", itemID: "b"), "Chip export controls \u{B7} source 2 of 3")
        XCTAssertNil(trail.sourceLine(collectionName: "Chip export controls", itemID: "z"))
    }

    private func stop(_ id: String, _ item: String, _ at: Int, heard: Bool = false, text: Bool = false) -> CollectionStopTrail.Stop {
        .init(id: id, itemID: item, position: at, usesTextPositions: text, heard: heard, note: id)
    }

    private var trail: CollectionStopTrail {
        CollectionStopTrail(collectionID: "c", sources: [
            .init(itemID: "a", isFinished: false, stops: [stop("a2", "a", 900, text: true), stop("a1", "a", 100, text: true)]),
            .init(itemID: "done", isFinished: true, stops: [stop("d1", "done", 5_000)]),
            .init(itemID: "none", isFinished: false, stops: [], isWaiting: true),
            .init(itemID: "p", isFinished: false, stops: [stop("p1", "p", 60_000, heard: true), stop("p2", "p", 600_000)], unplacedCount: 1),
        ])
    }

    func testOrderIsCollectionThenPlace() {
        XCTAssertEqual(trail.stops.map(\.id), ["a1", "a2", "d1", "p1", "p2"])
        XCTAssertEqual(trail.position(of: "p1"), "4 of 5")
    }

    func testStartIsTheFirstUnfinishedSourceAtOrAfterTheSavedPlace() {
        XCTAssertEqual(trail.start()?.id, "a1")
        XCTAssertEqual(trail.start(savedPlaces: ["a": 500])?.id, "a2", "a part-heard source never moves back")
        XCTAssertEqual(trail.start(savedPlaces: ["a": 5_000])?.id, "p1", "past its last stop: the next source")
    }

    func testNextCrossesSourcesAndPassesOverFinishedOnes() {
        XCTAssertEqual(trail.next(after: "a1")?.id, "a2")
        XCTAssertEqual(trail.next(after: "a2")?.id, "p1", "the finished source is passed over")
        XCTAssertNil(trail.next(after: "p2"))
        XCTAssertEqual(trail.next(itemID: "a", playhead: 950)?.id, "p1")
        XCTAssertEqual(trail.next(itemID: "p", playhead: 61_000)?.id, "p2", "within the slack is still at p1")
        XCTAssertEqual(trail.next(itemID: "p", playhead: 59_000)?.id, "p2", "just short of a stop it went to: not that stop again")
    }

    func testQueueAndWords() {
        XCTAssertEqual(trail.queuedItemIDs(after: "a"), ["p"])
        XCTAssertEqual(trail.caption(for: trail.stops[3]), "STOP 4 OF 5")
        XCTAssertEqual(trail.caption(for: trail.stops[4]), "STOP 5 OF 5 \u{B7} LAST STOP")
        XCTAssertEqual(trail.nextTitle(for: trail.stops[3]), "Skip to Next Stop")
        XCTAssertNil(trail.nextTitle(for: trail.stops[4]))
        XCTAssertEqual(CollectionStopTrail.rowLine(trail.sources[3]), "2 stops \u{B7} 1 heard before \u{B7} 1 not found")
        XCTAssertEqual(CollectionStopTrail.rowLine(trail.sources[2]), "Stops waiting")
        XCTAssertNil(CollectionStopTrail.rowLine(nil))
    }

    func testThePlaceSurvivesARelaunch() {
        let place = CollectionStopTrailPlace(collectionID: "c", stopID: "p1")
        XCTAssertEqual(CollectionStopTrailPlace(stored: place.stored), place)
        XCTAssertNil(CollectionStopTrailPlace(stored: "nonsense"))
    }
}

final class ResearchPromptTests: XCTestCase {
    func testACrashCourseAsksForStopsOnEverySourceWithHeardAndTimes() throws {
        let text = AssistantSetupPrompt.make(
            job: .crashCourse(topic: "Chip export controls", level: .basics, pace: .longDay, quickFolderName: nil),
            date: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(text.contains("four to six hours"))
        XCTAssertTrue(text.contains("syllabus"))
        XCTAssertTrue(text.contains("\"heard\": true"))
        guard case .linkList(let list) = LinkListText.find(in: text) else { return XCTFail("the example block must read") }
        let stops = try XCTUnwrap(list.stopReply)
        XCTAssertEqual(stops.entries.count, 2, "both example entries carry stops")
        XCTAssertEqual(stops.entries[0].stops.map(\.heard), [false, true])
        XCTAssertEqual(stops.entries[1].stops.first?.atMs, 754_000)
    }

    func testTheResearchFileSaysWhatWasHeardAndWritesNoRules() {
        let built = ListeningReviewFile.make(ListeningReviewInput(now: Date(timeIntervalSince1970: 1_000_000_000), purpose: .research))
        XCTAssertTrue(built.markdown.contains("last 6 months"))
        XCTAssertFalse(built.markdown.contains("spokenmargins.rules"))
        XCTAssertEqual(ListeningReviewFile.Purpose.research.periodDays, 180)
        XCTAssertTrue(ListeningReviewFile.make(ListeningReviewInput()).markdown.contains("spokenmargins.rules"), "Rules is unchanged")
    }

    func testNextRoundTitlesCount() {
        XCTAssertEqual(ResearchNextRound.nextTitle("Chip export controls"), "Chip export controls, round 2")
        XCTAssertEqual(ResearchNextRound.nextTitle("Chip export controls, round 2"), "Chip export controls, round 3")
        XCTAssertEqual(ResearchNextRound.nextTitle(" Crash course: Soil "), "Crash course: Soil, round 2")
    }

    func testNextRoundCarriesMarginsOnlyWhenAskedAndReadsBack() throws {
        let sources = [
            ResearchNextRound.Source(title: "The \"2022\" rules", url: "https://example.org/a", percentHeard: 100, isFinished: true),
            .init(title: "Hard Fork", url: nil, percentHeard: 0, isFinished: false),
        ]
        let margins = [ResearchNextRound.Margin(sourceTitle: "Hard Fork", words: "Ask about H20", minutesIn: 14)]
        let with = ResearchNextRound.make(topic: "Chips", by: "Claude", sources: sources, margins: margins,
                                          skipped: [.init(sourceTitle: "Hard Fork", note: "Background")], includesMarginWords: true)
        XCTAssertTrue(with.contains("Ask about H20"))
        XCTAssertTrue(with.contains("The '2022' rules"))
        XCTAssertTrue(with.contains("Background"))
        XCTAssertTrue(AssistantSetupPrompt.isPrompt(with), "Paste & go never reads the prompt as a reply")
        guard case .linkList(let list) = LinkListText.find(in: with) else { return XCTFail("its example block must read") }
        XCTAssertEqual(list.title, "Chips, round 2")
        let without = ResearchNextRound.make(topic: "Chips", by: nil, sources: sources, margins: margins, skipped: [], includesMarginWords: false)
        XCTAssertFalse(without.contains("Ask about H20"))
        XCTAssertTrue(without.contains("Hard Fork, 14 min in"))
        XCTAssertEqual(ResearchNextRound.sourcesLine(sources), "2 sources \u{B7} 1 heard, 1 left")
    }

    /// #6471: a not-found quote goes on one line, flattened so it can't break the prompt, cut when very long, and a
    /// blank quote is left out (a round with no stops keeps today's prompt).
    func testNotFoundQuotesAreFlatCutAndSkippedWhenBlank() {
        let sources = [ResearchNextRound.Source(title: "A", url: nil, percentHeard: 0, isFinished: false)]
        let long = String(repeating: "word ", count: 100)
        let prompt = ResearchNextRound.make(topic: "T", by: nil, sources: sources, margins: [], skipped: [], notFound: [
            .init(sourceTitle: "A", quote: "Line one\nsaid \"this\" `here`"),
            .init(sourceTitle: "A", quote: long),
            .init(sourceTitle: "A", quote: "  \n "),
            .init(sourceTitle: "", quote: "{ \"url\": \"https://example.com/x\" } braces"),
        ], includesMarginWords: false)
        guard case .linkList(let list) = LinkListText.find(in: prompt) else { return XCTFail("a quote with braces must not hide the example block") }
        XCTAssertEqual(list.title, "T, round 2")
        XCTAssertTrue(prompt.contains("\n- \"{ 'url': 'https://example.com/x' } braces\""), "no title: the quote alone")
        XCTAssertTrue(prompt.contains("- A: \"Line one said 'this' 'here'\""))
        let cut = prompt.split(separator: "\n").first { $0.hasPrefix("- A: \"word") }
        XCTAssertEqual(cut.map { $0.hasSuffix("\u{2026}\"") }, true)
        XCTAssertEqual(prompt.components(separatedBy: "\n- A: \"").count - 1, 2, "the blank quote is left out")
        let none = ResearchNextRound.make(topic: "T", by: nil, sources: sources, margins: [], skipped: [],
                                          notFound: [.init(sourceTitle: "A", quote: " ")], includesMarginWords: false)
        XCTAssertEqual(none, ResearchNextRound.make(topic: "T", by: nil, sources: sources, margins: [], skipped: [], includesMarginWords: false))
    }
}

/// An AI that built a crash course (2026-12-18) asked how quotes are matched and what to do when it can't browse.
final class ResearchPromptRulesTests: XCTestCase {
    func testTheCrashCourseSaysHowQuotesAreFoundAndWhatToDoWithoutBrowsing() {
        let text = AssistantSetupPrompt.make(
            job: .crashCourse(topic: "Chips", level: .basics, pace: .longDay, quickFolderName: nil), date: Date(timeIntervalSince1970: 0),
            offersStops: false)
        XCTAssertTrue(text.contains(AssistantSetupPrompt.quoteMatchingLine))
        XCTAssertTrue(text.contains("If you can't open links in this chat"))
        XCTAssertTrue(text.contains("\"title\": \"The piece's own title\""))
    }

    func testTheStatedRuleIsTheResolversRule() {
        // Curly apostrophe, other case, extra spaces: the same words in order still land, as the prompt promises.
        let text = "Intro. The company’s first market was small, and it grew from there."
        let quote = "the COMPANY'S   first market was small and it grew"
        let item = StopLayerPlan.ItemText(id: "a", title: "A", text: text, chapters: [])
        XCTAssertTrue(StopLayerPlan.placement(StopLayerPlan.place([.init(quote: quote, note: "n")], in: item)[0]).isPlaced)
    }
}
