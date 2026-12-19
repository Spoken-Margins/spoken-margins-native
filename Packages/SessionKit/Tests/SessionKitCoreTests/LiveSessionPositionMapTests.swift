import Foundation
import XCTest
@testable import SessionKit

/// #2481, owner rule 2026-10-22: a Margin's source position = start position + elapsed wall time × rate, where
/// the rate comes from the end position when there is one; estimates are "about"; transcript anchors override.
final class LiveSessionPositionMapTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(start: Int?, end: Int?, wallSeconds: Double?) -> LiveSession {
        LiveSession(
            id: "s", kind: .audiobook, startedAt: t0, endedAt: wallSeconds.map { t0.addingTimeInterval($0) },
            startPositionMs: start, endPositionMs: end
        )
    }

    func testOneAndAHalfSpeedWithNoPauses() throws {
        // 10 minutes of wall time covered 15 minutes of the book.
        let live = session(start: 3_600_000, end: 4_500_000, wallSeconds: 600)
        XCTAssertEqual(LiveSessionPositionMap.rate(for: live), 1.5, accuracy: 1e-9)
        let position = try XCTUnwrap(LiveSessionPositionMap.position(at: t0.addingTimeInterval(200), in: live))
        XCTAssertEqual(position.ms, 3_900_000)
        XCTAssertTrue(position.isApproximate)
        XCTAssertEqual(position.label, "about 1:05:00")
    }

    func testAMidSessionPauseIsAveragedIn() throws {
        // 20 minutes on the clock, 5 of them paused: 15 minutes of the book at 1×, so the rate is 0.75.
        let live = session(start: 0, end: 900_000, wallSeconds: 1_200)
        XCTAssertEqual(LiveSessionPositionMap.rate(for: live), 0.75, accuracy: 1e-9)
        XCTAssertEqual(LiveSessionPositionMap.position(at: t0.addingTimeInterval(600), in: live)?.ms, 450_000)
        // Past the end of the session it stays at the end position.
        XCTAssertEqual(LiveSessionPositionMap.position(at: t0.addingTimeInterval(5_000), in: live)?.ms, 900_000)
        // Before the start it stays at the start position.
        XCTAssertEqual(LiveSessionPositionMap.position(at: t0.addingTimeInterval(-30), in: live)?.ms, 0)
    }

    func testNoEndPositionMeansRealTime() {
        let live = session(start: 120_000, end: nil, wallSeconds: 600)
        XCTAssertEqual(LiveSessionPositionMap.rate(for: live), 1)
        XCTAssertEqual(LiveSessionPositionMap.position(at: t0.addingTimeInterval(90), in: live)?.ms, 210_000)
        // Still running: rate 1 even with an end position typed early.
        let running = session(start: 0, end: 60_000, wallSeconds: nil)
        XCTAssertEqual(LiveSessionPositionMap.rate(for: running), 1)
        XCTAssertNil(LiveSessionPositionMap.position(at: t0, in: session(start: nil, end: nil, wallSeconds: nil)))
    }

    func testAnEndBeforeTheStartIsRejected() {
        XCTAssertThrowsError(try LiveSessionPositionMap.validate(startPositionMs: 600_000, endPositionMs: 300_000)) {
            XCTAssertEqual($0 as? LiveSessionPositionMap.Failure, .endBeforeStart)
        }
        XCTAssertNoThrow(try LiveSessionPositionMap.validate(startPositionMs: 0, endPositionMs: 0))
        XCTAssertNoThrow(try LiveSessionPositionMap.validate(startPositionMs: 0, endPositionMs: nil))
        // A stored bad end is ignored rather than trusted.
        XCTAssertEqual(LiveSessionPositionMap.rate(for: session(start: 600_000, end: 300_000, wallSeconds: 600)), 1)
    }

    func testAnchorsOverrideTheEstimateWithinTheirSpan() throws {
        let live = session(start: 0, end: 600_000, wallSeconds: 600)
        let anchors = [
            LiveSessionPositionMap.Anchor(wallTime: t0.addingTimeInterval(100), positionMs: 200_000),
            LiveSessionPositionMap.Anchor(wallTime: t0.addingTimeInterval(300), positionMs: 300_000)
        ]
        let pinned = try XCTUnwrap(LiveSessionPositionMap.position(at: t0.addingTimeInterval(100), in: live, anchors: anchors))
        XCTAssertEqual(pinned, .init(ms: 200_000, isApproximate: false))
        XCTAssertEqual(pinned.label, "3:20")
        // Halfway between the anchors: halfway between their positions, not the estimate's 200 s.
        XCTAssertEqual(LiveSessionPositionMap.position(at: t0.addingTimeInterval(200), in: live, anchors: anchors), .init(ms: 250_000, isApproximate: true))
        // Outside their span, the start/end estimate.
        XCTAssertEqual(LiveSessionPositionMap.position(at: t0.addingTimeInterval(400), in: live, anchors: anchors)?.ms, 400_000)
    }

    func testParsingWhatTheListenerTypes() {
        XCTAssertEqual(LiveSessionPositionMap.parse("2"), 120_000)
        XCTAssertEqual(LiveSessionPositionMap.parse("2:00"), 120_000)
        XCTAssertEqual(LiveSessionPositionMap.parse(" 1:23:10 "), 4_990_000)
        XCTAssertNil(LiveSessionPositionMap.parse(""))
        XCTAssertNil(LiveSessionPositionMap.parse("chapter 4"))
    }

    /// A long number typed or pasted into a clock field trapped on overflow and crashed the app (#6437). Its neighbours:
    /// nothing past a week (`LiveSessionPlace.range(of: .time)`) is a time, and nothing traps.
    func testAClockFieldRefusesWhatIsNoTimeAndNeverTraps() {
        let week = 604_800_000
        let rows: [(String, Int?)] = [
            ("", nil),
            ("   ", nil),
            ("0", 0),
            ("-5", nil),
            ("-1:00", nil),
            ("1:-5", nil),
            ("10080", week), // a week of minutes
            ("10081", nil),
            ("168:00:00", week),
            ("168:00:01", nil),
            ("200000000000000", nil), // bare minutes that overflow
            ("153722867280912930", nil), // just under Int.max / 60
            ("99999999999999999999999", nil), // past Int
            ("99999999999999999:00", nil), // minutes in m:ss that overflow
            ("9999999999999999:00:00", nil), // hours that overflow
            ("2562047788015216:00:00", nil), // hours just past Int.max / 3_600_000
            ("0:99999999999999999:00", nil),
            ("\u{0663}", nil), // Arabic-Indic three: a number, but not one Int reads
            ("\u{0661}\u{0662}:\u{0663}\u{0660}", nil),
            ("\u{00BD}", nil), // ½
            ("0001:30", 90_000),
            ("1:23:10", 4_990_000),
        ]
        for (typed, expected) in rows {
            XCTAssertEqual(LiveSessionPositionMap.parse(typed), expected, typed)
        }
        for typed in ["200000000000000", "99999999999999999:00", "99999999999999999999999"] {
            let read = LiveSessionWhere.interpret(clockText: typed, whereText: "", kind: .audiobook)
            XCTAssertNil(read.positionMs, typed)
        }
    }

    /// The same overflow in the transcript importer's clock readers and in a typed time place.
    func testTranscriptClockReadersAndATypedTimePlaceNeverTrap() {
        XCTAssertEqual(TranscriptImport.clockMs("00:00:03,500"), 3_500)
        XCTAssertEqual(TranscriptImport.clockMs("1:02:03"), 3_723_000)
        XCTAssertNil(TranscriptImport.clockMs("9999999999999999:00:00"))
        XCTAssertNil(TranscriptImport.clockMs("99999999999999999:00"))
        XCTAssertEqual(TranscriptImport.spelledMs("1 hour 2 minutes 3 seconds"), 3_723_000)
        XCTAssertNil(TranscriptImport.spelledMs("9999999999999999 hours 0 seconds"))
        XCTAssertEqual(LiveSessionPlace.parseWhole("90", defaultUnit: .time)?.value, 5_400_000)
        XCTAssertNil(LiveSessionPlace.parseWhole("99999999999999999999999", defaultUnit: .time))
        XCTAssertNil(LiveSessionPlace.parseWhole("10081", defaultUnit: .time))
    }

    func testAMeetingClockAtTheStartSetsTheTranscriptZero() {
        let live = LiveSession(id: "m", kind: .meeting, startedAt: t0, startPositionMs: 120_000)
        let transcript = ImportedTranscript(format: .webVTT, cues: [TranscriptCue(startMs: 0, endMs: 1_000, text: "Hello there everyone")])
        XCTAssertEqual(TranscriptAlignment.fallbackStart(transcript: transcript, session: live, roughStart: nil).date, t0.addingTimeInterval(-120))
    }
}

/// Owner rule 2026-10-22 (final): every position is kept; the player uses a confident transcript match, else
/// the listener's setting, else the estimate.
final class LiveSessionPrecedenceTests: XCTestCase {
    func testAListenerPositionIsKeptBesideAMatchThatPlacesTheMargin() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var live = LiveSession(id: "s", kind: .meeting, startedAt: start, startPositionMs: 0)
        var margin = live.margin(id: "m", text: "we should move the launch to April", markedAt: start.addingTimeInterval(500))
        margin.listenerPositionMs = 480_000
        live.margins = [margin, live.margin(id: "n", text: "no words in common here", markedAt: start.addingTimeInterval(700))]
        live.margins[1].listenerPositionMs = 690_000
        let transcript = ImportedTranscript(format: .webVTT, cues: [
            TranscriptCue(startMs: 0, endMs: 10_000, text: "Hello and welcome everyone"),
            TranscriptCue(startMs: 600_000, endMs: 620_000, text: "I think we should move the launch to April.")
        ])
        let placed = TranscriptAlignment.align(session: live, transcript: transcript).placed
        XCTAssertEqual(placed[0].source, .transcriptMatch)
        XCTAssertEqual(placed[0].listenerMs, 480_000)
        XCTAssertEqual(placed[1].source, .listener)
        XCTAssertEqual(placed[1].offsetMs, 690_000)
        XCTAssertNotNil(placed[1].estimateMs)
    }

    func testPositionOfAMarginPrefersTheListenerOverTheEstimate() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let live = LiveSession(id: "s", kind: .audiobook, startedAt: start, startPositionMs: 0)
        var margin = live.margin(id: "m", text: "x", markedAt: start.addingTimeInterval(60))
        XCTAssertEqual(LiveSessionPositionMap.position(of: margin, in: live)?.ms, 60_000)
        margin.listenerPositionMs = 65_000
        XCTAssertEqual(LiveSessionPositionMap.position(of: margin, in: live), .init(ms: 65_000, isApproximate: true, isListenerSet: true))
    }
}
