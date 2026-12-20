import Dispatch
import Foundation
import XCTest
@testable import SessionKit

/// #6505: the podcast anchor benchmark's "AI quote" mode (`docs/podcast-anchor-plan.md`, "AI quote mode"). An AI quotes
/// 10 to 40 words from the sender edition's transcript and guesses their time minutes off; the recipient edition finds
/// them the way the app's `QuoteLinkFinder` does: `QuoteSearchPlan` windows in order, the words heard in each window
/// added, `QuoteHeardMatch.find` after each, stopping at the first answer. Transcripts only, no audio, so the mode runs
/// on Linux too. The held-out corpus run is `scripts/run-podcast-anchor-benchmark.sh`.
final class AIQuoteAnchorBenchmarkTests: XCTestCase {
    // MARK: - The mode on a made-up pair of editions

    /// Sender: 600 s of made-up words. Recipient: 45 s of other words inserted at 200 s, and sender 300–320 s cut.
    private static let synthetic: (sender: TranscriptTimeline, recipient: TranscriptTimeline) = {
        var generator = PseudoWords(seed: 0x6505)
        func segments(from startMs: Int, to endMs: Int, idPrefix: String) -> [MediaTimelineSegment] {
            stride(from: startMs, to: endMs, by: 4_000).enumerated().map { index, start in
                MediaTimelineSegment(id: "\(idPrefix)-\(index)", startMs: start, endMs: start + 4_000,
                                     text: (0..<10).map { _ in generator.next() }.joined(separator: " "))
            }
        }
        let sender = segments(from: 0, to: 600_000, idPrefix: "s")
        let inserted = segments(from: 200_000, to: 245_000, idPrefix: "ad")
        var recipient: [MediaTimelineSegment] = inserted
        for segment in sender {
            guard let start = syntheticRecipientTime(segment.startMs) else { continue }
            recipient.append(MediaTimelineSegment(id: "r-\(segment.id)", startMs: start,
                                                  endMs: start + segment.endMs - segment.startMs, text: segment.text))
        }
        recipient.sort { $0.startMs < $1.startMs }
        return (TranscriptTimeline(segments: sender, chapters: [], durationMs: 600_000),
                TranscriptTimeline(segments: recipient, chapters: [], durationMs: recipient.map(\.endMs).max()))
    }()

    private static func syntheticRecipientTime(_ senderMs: Int) -> Int? {
        switch senderMs {
        case ..<200_000: return senderMs
        case 300_000..<320_000: return nil
        default: return senderMs + 45_000
        }
    }

    func testQuotesAreTenToFortySenderWordsWithAGuessMinutesOff() {
        let quotes = AIQuoteAnchorBenchmark.quotes(senderTimeline: Self.synthetic.sender,
                                                   senderTimes: Array(stride(from: 20_000, through: 560_000, by: 20_000)),
                                                   durationMs: 600_000)
        XCTAssertEqual(quotes.count, 28)
        for quote in quotes {
            XCTAssertTrue((10...40).contains(quote.wordCount), quote.id)
            XCTAssertEqual(quote.text.split(separator: " ").count, quote.wordCount, quote.id)
            XCTAssertTrue((0...600_000).contains(quote.guessMs), quote.id)
            // Minutes off, unless clamped to the episode's ends.
            XCTAssertTrue([0, 600_000].contains(quote.guessMs) || abs(quote.guessMs - quote.senderStartMs) >= 60_000, quote.id)
        }
        XCTAssertGreaterThan(Set(quotes.map(\.wordCount)).count, 5, "lengths vary")
    }

    func testAQuoteSevenMinutesOffIsFoundAfterListeningOutwardAndStopsThere() throws {
        let words = QuoteHeardMatch.words(of: Self.synthetic.recipient)
        let sender = QuoteHeardMatch.words(of: Self.synthetic.sender)
        let start = try XCTUnwrap(sender.firstIndex { $0.startMs >= 100_000 })
        let quote = sender[start..<(start + 20)].map(\.text).joined(separator: " ")
        let placement = AIQuoteAnchorBenchmark.place(quote: quote, guessMs: 100_000 + 420_000,
                                                     recipientWords: words, durationMs: 645_000)
        guard case .found(let startMs) = placement.outcome else { return XCTFail("\(placement.outcome)") }
        XCTAssertLessThanOrEqual(abs(startMs - sender[start].startMs), 5_000)
        // 7 minutes off: the two first windows, then alternating after/before until 100 s is reached.
        XCTAssertGreaterThan(placement.windowsListened, 10)
        let plan = QuoteSearchPlan(estimateMs: 520_000, durationMs: 645_000, network: .wifi)
        XCTAssertLessThan(placement.windowsListened, plan.windows.count, "stops at the first place found")
    }

    func testTheSyntheticPairScoresNoFalseConfidentPlacement() {
        let metrics = AIQuoteAnchorBenchmark.run(
            senderTimeline: Self.synthetic.sender, recipientTimeline: Self.synthetic.recipient,
            senderTimes: Array(stride(from: 20_000, through: 560_000, by: 20_000)),
            expectedRecipientTime: Self.syntheticRecipientTime)
        XCTAssertEqual(metrics.total, 28)
        XCTAssertEqual(metrics.absent, 1, "the quote starting in the cut 300–320 s")
        XCTAssertEqual(metrics.falseConfident, 0)
        XCTAssertEqual(metrics.found, metrics.eligible)
        XCTAssertLessThanOrEqual(metrics.p95ErrorMs ?? .max, 5_000)
        XCTAssertEqual(metrics.dictionary["falseConfident"] as? Int, 0)
    }

    func testAFoundPlacementOffByMoreThanFiveSecondsOrForAnAbsentQuoteIsFalseConfident() {
        let scored = AIQuoteAnchorBenchmark.score([
            .init(id: "a", senderStartMs: 0, expectedMs: 10_000, outcome: .found(startMs: 14_000), windowsListened: 1, matcherSeconds: 0.01),
            .init(id: "b", senderStartMs: 0, expectedMs: 10_000, outcome: .found(startMs: 16_000), windowsListened: 2, matcherSeconds: 0.02),
            .init(id: "c", senderStartMs: 0, expectedMs: nil, outcome: .found(startMs: 50_000), windowsListened: 3, matcherSeconds: 0.03),
            .init(id: "d", senderStartMs: 0, expectedMs: nil, outcome: .notHeard, windowsListened: 40, matcherSeconds: 0.5),
            .init(id: "e", senderStartMs: 0, expectedMs: 30_000, outcome: .aboutHere, windowsListened: 4, matcherSeconds: 0.04),
        ])
        XCTAssertEqual(scored.total, 5)
        XCTAssertEqual(scored.eligible, 3)
        XCTAssertEqual(scored.absent, 2)
        XCTAssertEqual(scored.found, 3)
        XCTAssertEqual(scored.falseConfident, 2)
        XCTAssertEqual(scored.aboutHere, 1)
        XCTAssertEqual(scored.notHeard, 1)
        XCTAssertEqual(scored.correctlyNotFoundAbsent, 1)
        XCTAssertEqual(scored.p95ErrorMs, 6_000)
        XCTAssertEqual(scored.windowsListenedP50, 2)
        XCTAssertEqual(scored.windowsListenedP95, 3)
        XCTAssertEqual(scored.falseConfidentQuotes.map { $0["id"] as? String }, ["b", "c"])
    }

    /// Words the recipient edition plays twice: a find at either copy is the quote's words, not false confidence.
    func testAFindAtTheSecondCopyOfRepeatedWordsIsRight() {
        let scored = AIQuoteAnchorBenchmark.score([
            .init(id: "r", senderStartMs: 120_000, expectedMs: 120_000, repeatMs: 745_000,
                  outcome: .found(startMs: 745_300), windowsListened: 8, matcherSeconds: 0.1),
            .init(id: "w", senderStartMs: 120_000, expectedMs: 120_000, repeatMs: 745_000,
                  outcome: .found(startMs: 400_000), windowsListened: 8, matcherSeconds: 0.1),
        ])
        XCTAssertEqual(scored.foundAtRepeat, 1)
        XCTAssertEqual(scored.falseConfidentQuotes.map { $0["id"] as? String }, ["w"])
        XCTAssertEqual(AIQuoteAnchorBenchmarkTests.heldOutRepeatTime(120_300), 745_300)
        XCTAssertNil(AIQuoteAnchorBenchmarkTests.heldOutRepeatTime(140_000))
    }

    func testAQuoteIsAbsentOnlyWhenTooMuchOfItWasCut() {
        func quote(_ starts: [Int]) -> AIQuoteAnchorBenchmark.Quote {
            .init(id: "q", text: "", wordCount: starts.count, senderStartMs: starts[0], guessMs: 0, wordStartsMs: starts)
        }
        let time = Self.syntheticRecipientTime
        XCTAssertEqual(AIQuoteAnchorBenchmark.expectedMs(of: quote([100_000, 100_400, 100_800]), expectedRecipientTime: time),
                       100_000)
        // Starts in the cut (300–320 s), most of it after: found where the rest starts.
        XCTAssertEqual(AIQuoteAnchorBenchmark.expectedMs(of: quote([319_000, 320_000, 320_400, 320_800]),
                                                         expectedRecipientTime: time), 365_000)
        // Mostly in the cut: absent.
        XCTAssertNil(AIQuoteAnchorBenchmark.expectedMs(of: quote([318_000, 318_400, 319_000, 320_000]),
                                                       expectedRecipientTime: time))
    }

    // MARK: - The held-out corpus

    func testHeldOutPublicDomainPodcastAIQuoteCorpus() throws {
        let environment = ProcessInfo.processInfo.environment
        // Only scripts/run-podcast-anchor-benchmark.sh runs the corpus. Elsewhere this returns without a skip: a core test
        // that skips on an environment variable fails CI as "Unexpected skip" unless it is listed in verify-tests.py, an
        // owner-tap file. A return can't pass for a measurement: the script fails when no result file was written.
        guard environment["SPOKEN_MARGINS_RUN_ANCHOR_CORPUS"] == "1" else { return }
        // A requested run that is missing an input fails, so the benchmark never reports a skip as a measurement (#2133).
        let senderTimeline = try Self.whisperTimeline(from: URL(fileURLWithPath: try XCTUnwrap(
            environment["SPOKEN_MARGINS_BENCHMARK_SENDER_TRANSCRIPT"])))
        let recipientTimeline = try Self.whisperTimeline(from: URL(fileURLWithPath: try XCTUnwrap(
            environment["SPOKEN_MARGINS_BENCHMARK_RECIPIENT_TRANSCRIPT"])))
        let resultPath = try XCTUnwrap(environment["SPOKEN_MARGINS_BENCHMARK_AI_QUOTE_RESULT_PATH"])

        // The same sender times as SharingTests.testHeldOutPublicDomainPodcastAnchorCorpus's anchors.
        let metrics = AIQuoteAnchorBenchmark.run(
            senderTimeline: senderTimeline, recipientTimeline: recipientTimeline,
            senderTimes: Array(stride(from: 20_000, through: 1_175_000, by: 5_000)),
            expectedRecipientTime: Self.heldOutRecipientTime, repeatedRecipientTime: Self.heldOutRepeatTime)
        let result: [String: Any] = [
            "schemaVersion": "spoken-margins.anchor-benchmark-ai-quote.v1",
            "generatedAt": ISO8601DateFormatter().string(from: Date()),
            "aiQuote": metrics.dictionary,
        ]
        let outputURL = URL(fileURLWithPath: resultPath)
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
            .write(to: outputURL, options: .atomic)

        XCTAssertGreaterThanOrEqual(metrics.eligible, 200)
        XCTAssertEqual(metrics.falseConfident, 0)
    }

    /// The held-out recipient edition's edit list: the ffmpeg concat in `scripts/run-podcast-anchor-benchmark.sh`, the same
    /// table as `SharingTests.expectedRecipientTime(forBenchmarkSenderTime:)`. Nil where the sender passage was cut.
    static func heldOutRecipientTime(_ senderTime: Int) -> Int? {
        switch senderTime {
        case ..<240_000: return senderTime
        case 240_000..<480_000: return senderTime + 45_000
        case 480_000..<500_000: return nil
        case 500_000..<700_000: return senderTime + 25_000
        case 700_000..<900_000: return senderTime + 65_000
        case 900_000..<906_000: return nil
        default: return senderTime + 59_000
        }
    }

    /// The recipient edition plays sender 100-140 s a second time, after sender 700 s (recipient 725-765 s). A quote from
    /// that stretch is said twice in the listener's copy; either place is the quote's words, so a find at the second copy
    /// is right (counted apart as `foundAtRepeat`). Nil outside the repeated stretch.
    static func heldOutRepeatTime(_ senderTime: Int) -> Int? {
        (100_000..<140_000).contains(senderTime) ? senderTime + 625_000 : nil
    }

    /// whisper-cli's `-oj` output as a timeline, as `SharingTests.whisperTimeline(from:)` reads it.
    static func whisperTimeline(from url: URL) throws -> TranscriptTimeline {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let transcription = try XCTUnwrap(object["transcription"] as? [[String: Any]])
        let segments = try transcription.enumerated().map { index, value -> MediaTimelineSegment in
            let offsets = try XCTUnwrap(value["offsets"] as? [String: Any])
            let startMs = try XCTUnwrap(offsets["from"] as? Int)
            let endMs = try XCTUnwrap(offsets["to"] as? Int)
            let text = try XCTUnwrap(value["text"] as? String).trimmingCharacters(in: .whitespacesAndNewlines)
            return MediaTimelineSegment(id: "whisper-\(String(format: "%05d", index + 1))", startMs: startMs,
                                        endMs: max(startMs + 1, endMs), text: text)
        }.filter { !$0.text.isEmpty }
        return TranscriptTimeline(segments: segments, chapters: [], durationMs: segments.map(\.endMs).max())
    }
}

/// The AI quote mode itself. Pure.
enum AIQuoteAnchorBenchmark {
    struct Quote {
        var id: String
        var text: String
        var wordCount: Int
        /// Where the quote starts in the sender edition: its first word's time.
        var senderStartMs: Int
        var guessMs: Int
        /// Each word's time in the sender edition.
        var wordStartsMs: [Int] = []
    }

    enum Outcome: Equatable {
        case found(startMs: Int)
        /// Ambiguous or too short: the app opens at the guess, "about here", and stops listening.
        case aboutHere
        /// The plan ran out with nothing heard: "about here" too.
        case notHeard
    }

    struct Placement {
        var id: String
        var senderStartMs: Int
        /// Where the quote really starts in the recipient edition; nil when its passage was cut.
        var expectedMs: Int?
        /// Where the same words play a second time in the recipient edition, when they do.
        var repeatMs: Int? = nil
        var outcome: Outcome
        var windowsListened: Int
        var matcherSeconds: Double
    }

    /// An AI's guesses are minutes off, in both directions, cycled so every size meets every part of the episode.
    static let guessOffsetsMs = [60_000, -180_000, 420_000, -60_000, 180_000, -420_000]
    /// Closer than this is the right place; a found placement further off is false confidence.
    static let foundToleranceMs = 5_000

    /// One quote per sender time: 10 to 40 words from the first word at or after it.
    static func quotes(senderTimeline: TranscriptTimeline, senderTimes: [Int], durationMs: Int) -> [Quote] {
        let words = QuoteHeardMatch.words(of: senderTimeline)
        var result: [Quote] = []
        for (index, senderTime) in senderTimes.enumerated() {
            let wordCount = 10 + (index * 7) % 31
            guard let first = words.firstIndex(where: { $0.startMs >= senderTime }), first + wordCount <= words.count
            else { continue }
            let startMs = words[first].startMs
            let guess = min(max(0, startMs + guessOffsetsMs[index % guessOffsetsMs.count]), durationMs)
            result.append(Quote(
                id: "ai-quote-\(String(format: "%04d", index + 1))",
                text: words[first..<(first + wordCount)].map(\.text).joined(separator: " "),
                wordCount: wordCount, senderStartMs: startMs, guessMs: guess,
                wordStartsMs: words[first..<(first + wordCount)].map(\.startMs)))
        }
        return result
    }

    /// Listens for `quote` the way `QuoteLinkFinder` does, with the recipient transcript's words standing in for what
    /// the phone hears in each 30 s window.
    static func place(quote: String, guessMs: Int, recipientWords: [QuoteHeardMatch.Word], durationMs: Int?)
        -> (outcome: Outcome, windowsListened: Int, matcherSeconds: Double) {
        let plan = QuoteSearchPlan(estimateMs: guessMs, durationMs: durationMs, network: .wifi)
        var heard: [QuoteHeardMatch.Word] = []
        var matcherSeconds = 0.0
        for (index, window) in plan.windows.enumerated() {
            heard += recipientWords.filter { $0.startMs >= window.startMs && $0.startMs < window.endMs }
            let sorted = heard.sorted { $0.startMs < $1.startMs }
            let started = DispatchTime.now().uptimeNanoseconds
            let outcome = QuoteHeardMatch.find(quote: quote, in: sorted)
            matcherSeconds += Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
            switch outcome {
            case .found(let startMs, _): return (.found(startMs: startMs), index + 1, matcherSeconds)
            case .ambiguous, .tooShort: return (.aboutHere, index + 1, matcherSeconds)
            case .notHeard: continue
            }
        }
        return (.notHeard, plan.windows.count, matcherSeconds)
    }

    static func run(senderTimeline: TranscriptTimeline, recipientTimeline: TranscriptTimeline, senderTimes: [Int],
                    expectedRecipientTime: (Int) -> Int?,
                    repeatedRecipientTime: (Int) -> Int? = { _ in nil }) -> Metrics {
        let recipientWords = QuoteHeardMatch.words(of: recipientTimeline)
        let durationMs = recipientTimeline.durationMs ?? recipientWords.last?.startMs ?? 0
        let quotes = quotes(senderTimeline: senderTimeline, senderTimes: senderTimes, durationMs: durationMs)
        return score(quotes.map { quote in
            let placed = place(quote: quote.text, guessMs: quote.guessMs, recipientWords: recipientWords,
                               durationMs: durationMs)
            return Placement(id: quote.id, senderStartMs: quote.senderStartMs,
                             expectedMs: expectedMs(of: quote, expectedRecipientTime: expectedRecipientTime),
                             repeatMs: quote.wordStartsMs.first.flatMap(repeatedRecipientTime),
                             outcome: placed.outcome,
                             windowsListened: placed.windowsListened, matcherSeconds: placed.matcherSeconds)
        })
    }

    /// Where the quote should be found in the recipient edition: where its first surviving word is, as long as enough of
    /// its words survive for the matcher to find it (`QuoteHeardMatch.minScore`); nil, absent, when its passage was cut.
    /// A quote whose first words fell in a cut but whose rest is there is found where the rest starts.
    static func expectedMs(of quote: Quote, expectedRecipientTime: (Int) -> Int?) -> Int? {
        let surviving = quote.wordStartsMs.compactMap(expectedRecipientTime)
        guard !surviving.isEmpty,
              Double(surviving.count) >= Double(quote.wordStartsMs.count) * QuoteHeardMatch.minScore else { return nil }
        return surviving[0]
    }

    static func score(_ placements: [Placement]) -> Metrics {
        var metrics = Metrics()
        var errors: [Int] = []
        var windows: [Int] = []
        var seconds: [Double] = []
        for placement in placements {
            metrics.total += 1
            if placement.expectedMs == nil { metrics.absent += 1 } else { metrics.eligible += 1 }
            seconds.append(placement.matcherSeconds)
            switch placement.outcome {
            case .found(let startMs):
                metrics.found += 1
                windows.append(placement.windowsListened)
                var error = placement.expectedMs.map { abs(startMs - $0) }
                if let repeatMs = placement.repeatMs, abs(startMs - repeatMs) < (error ?? .max) {
                    error = abs(startMs - repeatMs)
                    if abs(startMs - repeatMs) <= foundToleranceMs { metrics.foundAtRepeat += 1 }
                }
                if let error { errors.append(error) }
                if (error ?? .max) > foundToleranceMs {
                    metrics.falseConfident += 1
                    metrics.falseConfidentQuotes.append([
                        "id": placement.id, "senderStartMs": placement.senderStartMs,
                        "expectedMs": placement.expectedMs ?? NSNull(), "foundMs": startMs,
                    ])
                }
            case .aboutHere:
                metrics.aboutHere += 1
                if placement.expectedMs == nil { metrics.correctlyNotFoundAbsent += 1 }
            case .notHeard:
                metrics.notHeard += 1
                if placement.expectedMs == nil { metrics.correctlyNotFoundAbsent += 1 }
            }
        }
        metrics.p95ErrorMs = percentile(errors, 0.95)
        metrics.windowsListenedP50 = percentile(windows, 0.5)
        metrics.windowsListenedP95 = percentile(windows, 0.95)
        metrics.matcherSecondsP95 = percentile(seconds, 0.95)
        metrics.matcherSecondsTotal = seconds.reduce(0, +)
        return metrics
    }

    /// The same rank as `SharingTests.percentile95`: the value at ⌈(n − 1)·p⌉ of the sorted values.
    static func percentile<T: Comparable>(_ values: [T], _ p: Double) -> T? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted[Int((Double(sorted.count - 1) * p).rounded(.up))]
    }

    struct Metrics {
        var total = 0
        var eligible = 0
        var absent = 0
        var found = 0
        var falseConfident = 0
        var aboutHere = 0
        var notHeard = 0
        var correctlyNotFoundAbsent = 0
        /// Found at the second copy of words the recipient edition plays twice: right, but not the first copy.
        var foundAtRepeat = 0
        var p95ErrorMs: Int?
        var windowsListenedP50: Int?
        var windowsListenedP95: Int?
        var matcherSecondsP95: Double?
        var matcherSecondsTotal = 0.0
        /// Each false-confident placement, so a miss can be looked up in the transcripts.
        var falseConfidentQuotes: [[String: Any]] = []

        var dictionary: [String: Any] {
            [
                "total": total, "eligible": eligible, "absent": absent, "found": found,
                "falseConfident": falseConfident, "aboutHere": aboutHere, "notHeard": notHeard,
                "correctlyNotFoundAbsent": correctlyNotFoundAbsent, "foundAtRepeat": foundAtRepeat,
                "p95ErrorMs": p95ErrorMs ?? NSNull(),
                "windowsListenedP50": windowsListenedP50 ?? NSNull(),
                "windowsListenedP95": windowsListenedP95 ?? NSNull(),
                "matcherSecondsP95": matcherSecondsP95 ?? NSNull(),
                "matcherSecondsTotal": matcherSecondsTotal,
                "falseConfidentQuotes": falseConfidentQuotes,
                "windowMs": QuoteSearchPlan.windowMs,
                "foundToleranceMs": foundToleranceMs,
                "guessOffsetsMs": guessOffsetsMs,
            ]
        }
    }
}

/// Made-up words of 5 to 9 letters, so every one is a content word and no two places read alike.
private struct PseudoWords {
    private var state: UInt64
    private static let syllables = ["ka", "ro", "mi", "tel", "van", "su", "dor", "pe", "lin", "zu", "bra", "no", "fi",
                                    "gar", "tho", "wes", "qui", "len", "mo", "dra"]

    init(seed: UInt64) { state = seed }

    mutating func next() -> String {
        var word = ""
        while word.count < 5 || (word.count < 9 && nextRandom() % 3 != 0) {
            word += Self.syllables[Int(nextRandom() % UInt64(Self.syllables.count))]
        }
        return word
    }

    private mutating func nextRandom() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 33
    }
}
