import Foundation
import XCTest
import SessionKitTestInputs
@testable import SessionKit

/// #6376: quote links (`docs/quote-links.md`). The parse and the matcher read the shared tables in
/// `Contracts/fixtures/quote-link/`, which the server and the web read too, so the three agree.
final class QuoteLinkTests: XCTestCase {
    // MARK: - Parse (Done when 3: caps, numbered stops, + and %20, missing fields, oversize refused whole)

    func testEveryParseCaseInTheSharedTable() throws {
        let table = try json("fixtures/quote-link/parse-cases.json")
        let cases = try XCTUnwrap(table["cases"] as? [[String: Any]])
        XCTAssertGreaterThan(cases.count, 10)
        for row in cases {
            let name = row["name"] as? String ?? "?"
            let url = try XCTUnwrap(URL(string: try XCTUnwrap(row["link"] as? String)), name)
            let result = QuoteLink.parse(url)
            if let refused = row["refused"] as? String {
                guard case .failure(let refusal) = result else { XCTFail("\(name): expected \(refused)"); continue }
                XCTAssertEqual("\(refusal)", refused, name)
                continue
            }
            guard case .success(let link) = result else { XCTFail("\(name): refused \(result)"); continue }
            let expect = try XCTUnwrap(row["expect"] as? [String: Any], name)
            XCTAssertEqual(link.episode.absoluteString, expect["episode"] as? String, name)
            XCTAssertEqual(link.by, expect["by"] as? String, name)
            let stops = try XCTUnwrap(expect["stops"] as? [[String: Any]], name)
            XCTAssertEqual(link.stops.count, stops.count, name)
            for (stop, want) in zip(link.stops, stops) {
                XCTAssertEqual(stop.number, want["number"] as? Int, name)
                XCTAssertEqual(stop.atMs, want["atMs"] as? Int, name)
                XCTAssertEqual(stop.quote, want["quote"] as? String, name)
                XCTAssertEqual(stop.note, want["note"] as? String, name)
                XCTAssertEqual(stop.quoteRefused, (want["quoteRefused"] as? Bool) ?? false, name)
            }
        }
    }

    func testANoteIsNeverLongerThanTheCap() {
        let long = String(repeating: "x", count: 500)
        XCTAssertLessThanOrEqual(QuoteLink.cleanNote(long)?.count ?? 0, QuoteLink.maxNoteCharacters)
        XCTAssertLessThanOrEqual(QuoteLink.cleanNote(String(repeating: "word ", count: 60))?.count ?? 0, QuoteLink.maxNoteCharacters)
    }

    func testTheSameLinkReadsAsAOneEntryLinkList() throws {
        let url = try XCTUnwrap(URL(string:
            "https://spokenmargins.com/q#episode=https%3A%2F%2Fa.example%2Fep.mp3&at=90&quote=one+two+three+four+five+six+seven+eight+nine+ten&note=Why&by=Claude"))
        guard case .success(let link) = QuoteLink.parse(url) else { return XCTFail("parses") }
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: link.linkListJSON()) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? String, "spoken-margins.link-list.v1")
        XCTAssertEqual(object["by"] as? String, "Claude")
        let entry = try XCTUnwrap((object["entries"] as? [[String: Any]])?.first)
        XCTAssertEqual(entry["url"] as? String, "https://a.example/ep.mp3")
        let stop = try XCTUnwrap((entry["stops"] as? [[String: Any]])?.first)
        XCTAssertEqual(stop["at"] as? Double, 90)
        XCTAssertEqual(stop["note"] as? String, "Why")
        // Today's link-list reader takes it as a link list (stops with `at` are read once #5872's stop fields land).
        guard case .linkList(let list) = LinkListFile.recognize(link.linkListJSON()) else { return XCTFail("a link list") }
        XCTAssertEqual(list.entries.first?.url, "https://a.example/ep.mp3")
    }

    func testOnlySpokenMarginsQAddressesAreQuoteLinks() throws {
        for (text, expected) in [
            ("https://spokenmargins.com/q#episode=x", true), ("https://spokenmargins.com/q/", true),
            ("https://SPOKENMARGINS.com/q", true), ("https://spokenmargins.proximitytoprogress.com/q", true),
            ("https://spokenmargins.com/l/abc", false), ("https://spokenmargins.com/qq", false),
            ("http://spokenmargins.com/q", false), ("https://example.com/q", false), ("https://spokenmargins.com/c/x", false),
        ] {
            XCTAssertEqual(QuoteLink.isQuoteLinkAddress(try XCTUnwrap(URL(string: text))), expected, text)
        }
    }

    // MARK: - Matcher (Done when 3: misheard words, smart quotes, numbers as words, a quote said twice, an invented quote)

    func testEveryMatchCaseInTheSharedTable() throws {
        let table = try json("fixtures/quote-link/match-cases.json")
        let heardSets = try XCTUnwrap(table["heard"] as? [String: [[String: Any]]])
        let cases = try XCTUnwrap(table["cases"] as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 10)
        for row in cases {
            let name = row["name"] as? String ?? "?"
            let heard = try XCTUnwrap(heardSets[try XCTUnwrap(row["heard"] as? String)], name).map {
                QuoteHeardMatch.Word($0["text"] as? String ?? "", startMs: $0["startMs"] as? Int ?? 0)
            }
            let outcome = QuoteHeardMatch.find(quote: try XCTUnwrap(row["quote"] as? String), in: heard)
            switch (row["expect"] as? String, outcome) {
            case ("found", .found(let startMs, let score)):
                let want = try XCTUnwrap(row["startMs"] as? Int, name)
                let tolerance = row["toleranceMs"] as? Int ?? 400
                XCTAssertLessThanOrEqual(abs(startMs - want), tolerance, "\(name): at \(startMs), want \(want)")
                XCTAssertGreaterThanOrEqual(score, QuoteHeardMatch.minScore, name)
            case ("ambiguous", .ambiguous(let starts)):
                XCTAssertGreaterThanOrEqual(starts.count, 2, name)
            case ("notHeard", .notHeard), ("tooShort", .tooShort):
                break
            default:
                XCTFail("\(name): expected \(row["expect"] ?? "?"), got \(outcome)")
            }
        }
    }

    func testNumbersReadTheWayTheyAreSaid() {
        XCTAssertEqual(QuoteHeardMatch.tokens("In 1999"), ["in", "nineteen", "ninety", "nine"])
        XCTAssertEqual(QuoteHeardMatch.tokens("2024"), ["twenty", "twenty", "four"])
        XCTAssertEqual(QuoteHeardMatch.tokens("2005"), ["two", "thousand", "five"])
        XCTAssertEqual(QuoteHeardMatch.tokens("1905"), ["nineteen", "oh", "five"])
        XCTAssertEqual(QuoteHeardMatch.tokens("1900"), ["nineteen", "hundred"])
        XCTAssertEqual(QuoteHeardMatch.tokens("120 and 7"), ["one", "hundred", "twenty", "seven"])
        XCTAssertEqual(QuoteHeardMatch.tokens("40%"), ["forty", "percent"])
        XCTAssertEqual(QuoteHeardMatch.tokens("12,500"), ["twelve", "thousand", "five", "hundred"])
        XCTAssertEqual(QuoteHeardMatch.tokens("0412345678"), ["zero", "four", "one", "two", "three", "four", "five", "six", "seven", "eight"])
        XCTAssertEqual(QuoteHeardMatch.tokens("Don’t STOP — café"), ["dont", "stop", "cafe"])
    }

    /// Neighbours of a number with a thousands comma or a decimal point (#6376 audit item 6). The server's
    /// `TestGroupedAndDecimalNumbers` (research/B4/server/internal/quote/quote_test.go) has the same rows.
    func testGroupedAndDecimalNumbers() {
        let rows: [(String, [String])] = [
            ("1,000", ["one", "thousand"]),
            ("1,999 people", ["one", "thousand", "nine", "hundred", "ninety", "nine", "people"]),
            ("999,999", ["nine", "hundred", "ninety", "nine", "thousand", "nine", "hundred", "ninety", "nine"]),
            ("1,000,000", ["one", "zero", "zero", "zero", "zero", "zero", "zero"]),
            ("3.5", ["three", "point", "five"]),
            ("3.14.", ["three", "point", "one", "four"]),
            ("1,000.5", ["one", "thousand", "point", "five"]),
            ("2024.5", ["twenty", "twenty", "four", "point", "five"]),
            ("in 1999.", ["in", "nineteen", "ninety", "nine"]),
            ("1, 2", ["one", "two"]),
            ("12,50", ["twelve", "fifty"]),
            ("1234,567", ["twelve", "thirty", "four", "five", "hundred", "sixty", "seven"]),
            ("v2.0", ["v2", "zero"]),
            ("3.5x", ["three", "5x"]),
            ("１,０００", ["one", "thousand"]),
        ]
        for (text, want) in rows { XCTAssertEqual(QuoteHeardMatch.tokens(text), want, text) }
    }

    func testTimesSpreadAcrossASegment() {
        let timeline = TranscriptTimeline(segments: [
            MediaTimelineSegment(id: "a", startMs: 10_000, endMs: 12_000, text: "one two three"),
        ], chapters: [])
        let words = QuoteHeardMatch.words(of: timeline)
        XCTAssertEqual(words.map(\.text), ["one", "two", "three"])
        XCTAssertEqual(words.first?.startMs, 10_000)
        XCTAssertTrue(words[1].startMs > 10_000 && words[2].startMs < 12_000)
    }

    // MARK: - Search plan (Done when 3: the widening order and budget)

    func testListeningStartsAMinuteAroundTheGuessThenWidensAfterThenBefore() {
        let plan = QuoteSearchPlan(estimateMs: 600_000, durationMs: 3_600_000, network: .wifi)
        XCTAssertEqual(plan.windows.prefix(4).map(\.startMs), [585_000, 615_000, 645_000, 555_000])
        XCTAssertTrue(plan.windows.allSatisfy { $0.lengthMs <= QuoteSearchPlan.windowMs })
        XCTAssertEqual(plan.windows.map(\.startMs).min(), 0)
        XCTAssertEqual(plan.windows.map(\.endMs).max(), 1_200_000)
        // Twenty minutes of audio at most: a 128 kbps episode stays under the 24 MB read budget.
        let total = plan.windows.reduce(0) { $0 + $1.lengthMs }
        XCTAssertLessThanOrEqual(total, 20 * 60_000)
        XCTAssertLessThan(total / 1_000 * 128_000 / 8, 24 * 1_024 * 1_024)
        // No stretch is heard twice.
        let sorted = plan.windows.sorted { $0.startMs < $1.startMs }
        for (a, b) in zip(sorted, sorted.dropFirst()) { XCTAssertLessThanOrEqual(a.endMs, b.startMs) }
    }

    func testCellularListensLessAndLowDataNotAtAll() {
        let cellular = QuoteSearchPlan(estimateMs: 600_000, durationMs: nil, network: .cellular)
        XCTAssertEqual(cellular.windows.map(\.startMs).min(), 420_000)
        XCTAssertEqual(cellular.windows.map(\.endMs).max(), 780_000)
        XCTAssertTrue(QuoteSearchPlan(estimateMs: 600_000, durationMs: nil, network: .constrained).windows.isEmpty)
    }

    func testAForwardOnlyPlanReachesAsFarAheadAndNeverGoesBack() {
        let plan = QuoteSearchPlan(estimateMs: 600_000, durationMs: nil, network: .wifi, forwardOnly: true)
        XCTAssertEqual(plan.windows.first, QuoteSearchPlan.Window(startMs: 585_000, lengthMs: 30_000))
        XCTAssertEqual(plan.windows.map(\.startMs), plan.windows.map(\.startMs).sorted())
        XCTAssertEqual(plan.windows.last?.endMs, 600_000 + QuoteSearchPlan.wifiReachMs)
        for (earlier, later) in zip(plan.windows, plan.windows.dropFirst()) {
            XCTAssertEqual(earlier.endMs, later.startMs, "no gap a passage could fall into")
        }
        XCTAssertEqual(QuoteSearchPlan(estimateMs: 600_000, durationMs: nil, network: .cellular, forwardOnly: true).windows.last?.endMs,
                       600_000 + QuoteSearchPlan.cellularReachMs)
        XCTAssertTrue(QuoteSearchPlan(estimateMs: 600_000, durationMs: nil, network: .constrained, forwardOnly: true).windows.isEmpty)
        XCTAssertEqual(QuoteSearchPlan(estimateMs: 5_000, durationMs: nil, network: .wifi, forwardOnly: true).windows.first?.startMs, 0)
    }

    func testTheEdgesOfTheEpisodeClipTheWindows() {
        let start = QuoteSearchPlan(estimateMs: 5_000, durationMs: 100_000, network: .wifi)
        XCTAssertEqual(start.windows.first, .init(startMs: 0, lengthMs: 30_000))
        XCTAssertEqual(start.windows.map(\.endMs).max(), 100_000)
        let late = QuoteSearchPlan(estimateMs: 9_000_000, durationMs: 100_000, network: .wifi)
        XCTAssertEqual(late.estimateMs, 100_000)
        XCTAssertTrue(late.windows.allSatisfy { $0.endMs <= 100_000 })
    }

    func testATimedTranscriptBeatsTheGuess() {
        let timeline = TranscriptTimeline(segments: [
            MediaTimelineSegment(id: "a", startMs: 1_000_000, endMs: 1_006_000,
                                 text: "the case for a fast takeoff rests almost entirely on one assumption"),
        ], chapters: [])
        let quote = "The case for a fast takeoff rests almost entirely on one assumption"
        XCTAssertEqual(QuoteSearchPlan.estimate(quote: quote, transcript: timeline, guessMs: 30_000).ms, 1_000_000)
        XCTAssertEqual(QuoteSearchPlan.estimate(quote: "nothing like it at all in this transcript here", transcript: timeline, guessMs: 30_000).ms, 30_000)
        XCTAssertEqual(QuoteSearchPlan.estimate(quote: nil, transcript: nil, guessMs: nil).ms, 0)
    }

    private func json(_ path: String) throws -> [String: Any] {
        let data = try TestInputs.data(.contracts, path)
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
