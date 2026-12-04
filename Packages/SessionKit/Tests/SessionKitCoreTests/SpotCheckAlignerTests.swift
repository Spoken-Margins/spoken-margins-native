import Foundation
import XCTest
@testable import SessionKit

/// #5712: lining up a page's text with 30-second spot checks of an episode that reads it.
///
/// The fixture is generated: a long article of made-up words, "read" at a pace set by word length with a little
/// jitter, so every sentence's true start is known. Windows are cut from that reading the way the on-device
/// recogniser reports one, phrases of a few words with one start and end each.
final class SpotCheckAlignerTests: XCTestCase {
    struct Reading {
        var article: String
        var sentenceStarts: [String: Int] // sentence text → true start
        var words: [(word: String, startMs: Int, endMs: Int)]
        var durationMs: Int
    }

    struct Seeded {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
    }

    static let syllables = ["ka", "lo", "mi", "ren", "tas", "vu", "dor", "pel", "sim", "ga", "noth", "ber", "qui", "zan", "fel", "tro"]

    /// `sentences` made-up sentences. A narrator reads them after an intro, slows to `slowFactor` for the sentences in
    /// `slowSentences`, skips those in `skippedSentences`, and stops before the last `unreadTail` sentences.
    static func reading(
        sentences count: Int,
        seed: UInt64 = 7,
        introMs: Int = 20_000,
        slowSentences: Range<Int> = 0..<0,
        slowFactor: Double = 1,
        skippedSentences: Range<Int> = 0..<0,
        unreadTail: Int = 0
    ) -> Reading {
        var random = Seeded(state: seed)
        var sentences: [String] = []
        for _ in 0..<count {
            let length = 8 + Int(random.next() * 10)
            let words = (0..<length).map { _ -> String in
                let parts = 1 + Int(random.next() * 3)
                return (0..<parts).map { _ in syllables[Int(random.next() * Double(syllables.count))] }.joined()
            }
            sentences.append(words.joined(separator: " ").capitalized + ".")
        }
        var clock = introMs
        var heard: [(String, Int, Int)] = [("this", 2_000, 2_300), ("is", 2_300, 2_500), ("a", 2_500, 2_600), ("narration", 2_600, 3_200)]
        var starts: [String: Int] = [:]
        for (index, sentence) in sentences.enumerated() where index < count - unreadTail {
            guard !skippedSentences.contains(index) else { continue }
            starts[sentence] = clock
            let factor = slowSentences.contains(index) ? slowFactor : 1
            for word in sentence.lowercased().split(separator: " ") {
                let bare = word.trimmingCharacters(in: .punctuationCharacters)
                let length = Int((Double(120 + 55 * bare.count) * factor * (0.9 + 0.2 * random.next())).rounded())
                heard.append((bare, clock, clock + length))
                clock += length + 40
            }
            clock += 350
        }
        return Reading(
            article: "Title Of The Piece\n" + sentences.joined(separator: " "),
            sentenceStarts: starts,
            words: heard,
            durationMs: clock + 15_000
        )
    }

    /// What the recogniser reports for one window: the words that start inside it, in phrases of five.
    static func window(_ reading: Reading, start: Int) -> SpotCheckWindow {
        let end = min(reading.durationMs, start + SpotCheckAligner.windowLengthMs)
        let inside = reading.words.filter { $0.startMs >= start && $0.endMs <= end }
        var segments: [MediaTimelineSegment] = []
        var index = 0
        while index < inside.count {
            let phrase = inside[index..<min(inside.count, index + 5)]
            segments.append(MediaTimelineSegment(
                id: "w\(start)-\(index)",
                startMs: phrase.first!.startMs,
                endMs: phrase.last!.endMs,
                text: phrase.map(\.word).joined(separator: " ")
            ))
            index += 5
        }
        return SpotCheckWindow(startMs: start, endMs: end, timeline: TranscriptTimeline(segments: segments, chapters: []))
    }

    /// Runs the first pass and the refinements the aligner asks for, like the app does.
    static func run(_ reading: Reading, article: String? = nil, passes: Int = 3) -> SpotCheckAligner.Result {
        var windows = SpotCheckAligner.firstPassStarts(durationMs: reading.durationMs).map { window(reading, start: $0) }
        var result = SpotCheckAligner.align(articleText: article ?? reading.article, windows: windows, durationMs: reading.durationMs)
        for _ in 0..<passes where !result.nextWindowStarts.isEmpty {
            windows += result.nextWindowStarts.map { window(reading, start: $0) }
            result = SpotCheckAligner.align(articleText: article ?? reading.article, windows: windows, durationMs: reading.durationMs)
        }
        return result
    }

    static func errors(_ timeline: TranscriptTimeline, _ reading: Reading) -> [Int] {
        timeline.segments.compactMap { segment in reading.sentenceStarts[segment.text].map { abs(segment.startMs - $0) } }
    }

    /// The probe hears three windows from the middle of a long episode, none at its very start or end, and all of a
    /// short one's windows when there are three or fewer (#5712 audit: a wrong page cost a whole first pass).
    func testProbeTakesThreeMiddleWindowsOfTheFirstPass() {
        let long = SpotCheckAligner.firstPassStarts(durationMs: 2 * 60 * 60 * 1_000)
        let probe = SpotCheckAligner.probeStarts(from: long)
        XCTAssertEqual(probe.count, 3)
        XCTAssertTrue(probe.allSatisfy(long.contains))
        XCTAssertFalse(probe.contains(long.first!))
        XCTAssertFalse(probe.contains(long.last!))
        XCTAssertEqual(probe, probe.sorted())
        XCTAssertEqual(SpotCheckAligner.probeStarts(from: [0, 10, 20]), [0, 10, 20])
        XCTAssertEqual(SpotCheckAligner.probeStarts(from: []), [])
    }

    /// A failed window comes back empty and hears no words, so it can't make a no-match verdict that lasts (#5712).
    func testAnEmptyWindowHeardNoWords() {
        let empty = SpotCheckWindow(startMs: 0, endMs: 30_000, timeline: TranscriptTimeline(segments: [], chapters: []))
        XCTAssertFalse(empty.heardWords)
        let spoken = SpotCheckWindow(startMs: 0, endMs: 30_000, timeline: TranscriptTimeline(segments: [
            MediaTimelineSegment(id: "w0", startMs: 1_000, endMs: 3_000, text: "the lab has built a long history"),
        ], chapters: []))
        XCTAssertTrue(spoken.heardWords)
    }

    static let emptyWindow = TranscriptTimeline(segments: [], chapters: [])

    /// #5712 audit on 5a8cd3e: the probe found the right page, then a burst of failed windows sank it below the line
    /// while most windows still heard words, and the run kept a lasting "no page lines up" for the episode's own page.
    func testFailedWindowsThatSinkTheRightPageKeepNoLastingVerdict() {
        let reading = Self.reading(sentences: 360)
        let ads = Self.reading(sentences: 360, seed: 99)
        let starts = SpotCheckAligner.firstPassStarts(durationMs: reading.durationMs)
        XCTAssertEqual(starts.count, 11)
        // Three windows are sponsor reads (words, but not the page's), three fail and come back empty, five are found.
        let windows = starts.enumerated().map { index, start -> SpotCheckWindow in
            switch index {
            case 0, 4, 9: return Self.window(ads, start: start)
            case 2, 6, 7: return SpotCheckWindow(startMs: start, endMs: start + SpotCheckAligner.windowLengthMs, timeline: Self.emptyWindow)
            default: return Self.window(reading, start: start)
            }
        }
        let result = SpotCheckAligner.align(articleText: reading.article, windows: windows, durationMs: reading.durationMs)
        guard case .noMatch(let anchored, _) = result.alignment else {
            return XCTFail("the setup needs the right page to miss the line, got \(result.alignment.status)")
        }
        XCTAssertEqual(anchored, 5)
        XCTAssertEqual(windows.filter(\.heardWords).count, 8, "most windows heard words")
        XCTAssertEqual(SpotCheckAligner.firstPassNoMatchVerdict(windows: windows, bestAnchoredWindows: anchored), .thisLaunch)
    }

    /// A page the episode doesn't read still gets a lasting verdict when the windows that heard nothing couldn't
    /// have lifted it over the line, so a wrong link isn't transcribed again on every launch.
    func testAWrongPageKeepsALastingVerdictWhenFailuresCouldNotHaveChangedIt() {
        let reading = Self.reading(sentences: 360)
        let other = Self.reading(sentences: 360, seed: 99).article
        var windows = SpotCheckAligner.firstPassStarts(durationMs: reading.durationMs).map { Self.window(reading, start: $0) }
        windows[3].timeline = Self.emptyWindow
        windows[5].timeline = Self.emptyWindow
        let result = SpotCheckAligner.align(articleText: other, windows: windows, durationMs: reading.durationMs)
        XCTAssertNil(result.alignment.timeline)
        XCTAssertEqual(
            SpotCheckAligner.firstPassNoMatchVerdict(windows: windows, bestAnchoredWindows: result.alignment.anchoredWindows),
            .acrossLaunches
        )
    }

    /// #5712 audit on 5a8cd3e: a probe window that heard nothing (music, silence, a failed read) left the episode
    /// unsettled, so it was probed again on every open. It settles for this launch, and lasts only when all heard words.
    func testAProbeWindowThatHeardNothingSettlesForThisLaunchOnly() {
        let reading = Self.reading(sentences: 360)
        let probe = SpotCheckAligner.probeStarts(from: SpotCheckAligner.firstPassStarts(durationMs: reading.durationMs))
            .map { Self.window(reading, start: $0) }
        XCTAssertEqual(SpotCheckAligner.probeNoMatchVerdict(probe: probe), .acrossLaunches)
        var music = probe
        music[1].timeline = Self.emptyWindow
        XCTAssertEqual(SpotCheckAligner.probeNoMatchVerdict(probe: music), .thisLaunch)
    }

    func testAnchoredWindowsReadsBothOutcomes() {
        XCTAssertEqual(SpotCheckAlignment.noMatch(anchoredWindows: 1, totalWindows: 3).anchoredWindows, 1)
        let timeline = TranscriptTimeline(segments: [], chapters: [], durationMs: 1)
        XCTAssertEqual(SpotCheckAlignment.aligned(timeline, anchoredWindows: 4, totalWindows: 5).anchoredWindows, 4)
    }

    func testFirstPassSpreadsWindowsFromStartToEnd() {
        let starts = SpotCheckAligner.firstPassStarts(durationMs: 7_772_000)
        XCTAssertEqual(starts.first, 0)
        XCTAssertEqual(starts.last, 7_772_000 - SpotCheckAligner.windowLengthMs)
        XCTAssertEqual(starts.count, 34, "one window every four minutes of a 2 h 10 min narration, both ends included")
        XCTAssertEqual(SpotCheckAligner.firstPassStarts(durationMs: 20_000), [0])
        XCTAssertEqual(SpotCheckAligner.firstPassStarts(durationMs: 0), [])
    }

    func testANarrationLinesUpWithinAFewSecondsFromSpotChecksAlone() throws {
        let reading = Self.reading(sentences: 500)
        let result = Self.run(reading)
        let timeline = try XCTUnwrap(result.alignment.timeline, result.alignment.status)
        let errors = Self.errors(timeline, reading).sorted()
        XCTAssertGreaterThan(errors.count, 480, "nearly every sentence gets a time")
        XCTAssertLessThan(errors[errors.count / 2], 1_500, "median error")
        XCTAssertLessThan(errors.last!, 6_000, "worst error")
        // A small slice of the episode was transcribed, not the whole.
        let windows = SpotCheckAligner.firstPassStarts(durationMs: reading.durationMs).count
        XCTAssertLessThan(Double(windows * SpotCheckAligner.windowLengthMs) / Double(reading.durationMs), 0.2)
    }

    func testAPageTheEpisodeDoesNotReadIsRejected() {
        let reading = Self.reading(sentences: 300)
        let other = Self.reading(sentences: 300, seed: 99).article
        let result = Self.run(reading, article: other)
        guard case .noMatch = result.alignment else {
            return XCTFail("expected no match, got \(result.alignment.status)")
        }
        XCTAssertTrue(result.nextWindowStarts.isEmpty)
    }

    func testASlowStretchAsksForMoreWindowsAndTheyFixIt() throws {
        let reading = Self.reading(sentences: 500, slowSentences: 200..<260, slowFactor: 1.6)
        let firstPass = SpotCheckAligner.firstPassStarts(durationMs: reading.durationMs).map { Self.window(reading, start: $0) }
        let first = SpotCheckAligner.align(articleText: reading.article, windows: firstPass, durationMs: reading.durationMs)
        XCTAssertFalse(first.nextWindowStarts.isEmpty, "the pace change is noticed")
        let refined = try XCTUnwrap(Self.run(reading).alignment.timeline)
        let firstErrors = Self.errors(try XCTUnwrap(first.alignment.timeline), reading)
        let refinedErrors = Self.errors(refined, reading)
        XCTAssertLessThan(refinedErrors.max()!, firstErrors.max()!, "refinement shrinks the worst error")
    }

    func testTextTheNarratorNeverReachedFallsOffTheEnd() throws {
        // A page's references and footnotes, which the narration skips, come after the last word read.
        let reading = Self.reading(sentences: 400, unreadTail: 120)
        let timeline = try XCTUnwrap(Self.run(reading).alignment.timeline)
        XCTAssertLessThan(timeline.segments.count, 400 - 100, "most of the unread tail is dropped")
        XCTAssertLessThanOrEqual(timeline.segments.last!.endMs, reading.durationMs)
        let errors = Self.errors(timeline, reading).sorted()
        XCTAssertLessThan(errors[errors.count / 2], 1_500)
    }

    func testSentencesComeOutInOrderWithoutOverlap() throws {
        let timeline = try XCTUnwrap(Self.run(Self.reading(sentences: 300, skippedSentences: 100..<110)).alignment.timeline)
        for (a, b) in zip(timeline.segments, timeline.segments.dropFirst()) {
            XCTAssertLessThanOrEqual(a.endMs, b.startMs)
            XCTAssertLessThan(a.startChar ?? 0, b.startChar ?? 0)
        }
    }

    func testTheRefinementBudgetIsKept() {
        let reading = Self.reading(sentences: 2_000, slowSentences: 0..<2_000, slowFactor: 1)
        var windows = SpotCheckAligner.firstPassStarts(durationMs: reading.durationMs).map { Self.window(reading, start: $0) }
        for _ in 0..<10 {
            let result = SpotCheckAligner.align(articleText: reading.article, windows: windows, durationMs: reading.durationMs)
            windows += result.nextWindowStarts.map { Self.window(reading, start: $0) }
        }
        XCTAssertLessThanOrEqual(windows.count, max(SpotCheckAligner.maximumWindows,
                                                    SpotCheckAligner.firstPassStarts(durationMs: reading.durationMs).count))
    }

    struct Silence: Error {}
    struct Offline: Error {}

    /// The real transcriber throws on a window with no words (intro music, an outro, a start past the real end of a
    /// file whose feed overstates its length). Found in review: one such window used to end the whole run.
    func testAWindowThatFailsIsKeptAsOneThatFoundNothing() async throws {
        let reading = Self.reading(sentences: 500)
        let starts = SpotCheckAligner.firstPassStarts(durationMs: reading.durationMs)
        var attempted: [Int] = []
        let windows = try await SpotCheckAligner.collectWindows(
            starts: starts + [reading.durationMs + 5_000],
            durationMs: reading.durationMs,
            stopsTheRun: { $0 is Offline },
            attempted: { attempted.append($0) }
        ) { start, _ in
            if start == 0 || start == starts.last { throw Silence() }
            return Self.window(reading, start: start).timeline
        }
        XCTAssertEqual(windows.map(\.startMs), starts, "every window kept, in order; the one past the end is never tried")
        XCTAssertEqual(attempted, starts)
        XCTAssertTrue(windows.first!.timeline.segments.isEmpty)
        let result = SpotCheckAligner.align(articleText: reading.article, windows: windows, durationMs: reading.durationMs)
        XCTAssertNotNil(result.alignment.timeline, result.alignment.status)
    }

    func testLosingTheConnectionStopsTheRun() async {
        let reading = Self.reading(sentences: 200)
        var attempted: [Int] = []
        do {
            _ = try await SpotCheckAligner.collectWindows(
                starts: SpotCheckAligner.firstPassStarts(durationMs: reading.durationMs),
                durationMs: reading.durationMs,
                stopsTheRun: { $0 is Offline },
                attempted: { attempted.append($0) }
            ) { start, _ in
                if start > 0 { throw Offline() }
                return Self.window(reading, start: start).timeline
            }
            XCTFail("expected the run to stop")
        } catch {
            XCTAssertTrue(error is Offline)
            XCTAssertEqual(attempted.count, 2, "the caller hears each start before it is tried, so it can clean up")
        }
    }

    func testShortEpisodesGetOneWindowAndNoSentencePastTheEnd() throws {
        XCTAssertEqual(SpotCheckAligner.firstPassStarts(durationMs: 45_000), [0], "two windows would overlap")
        let reading = Self.reading(sentences: 400)
        let timeline = try XCTUnwrap(Self.run(reading).alignment.timeline)
        XCTAssertTrue(timeline.segments.allSatisfy { $0.startMs < reading.durationMs && $0.endMs <= reading.durationMs })
    }
}
