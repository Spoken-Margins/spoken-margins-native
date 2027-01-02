import XCTest
@testable import SessionKit

/// #7152: hear a Margin with its pauses taken out. Each test fails if the offer, the counts or the picture says something
/// the share's cleanup would not do.
final class MarginPauseComparisonTests: XCTestCase {
    private func words(_ list: [(String, Int, Int)]) -> AlignedInterjectionTranscript {
        AlignedInterjectionTranscript(
            text: list.map(\.0).joined(separator: " "),
            segments: list.enumerated().map { .init(id: "w\($0.offset)", text: $0.element.0, startMs: $0.element.1, endMs: $0.element.2) })
    }

    private func pause(_ start: Int, _ end: Int, accepted: Bool = true) -> InterjectionCleanupDecision {
        .init(id: "p\(start)", kind: .longPause, startMs: start, endMs: end, accepted: accepted)
    }

    // MARK: Decisions

    func testPausesFoundInTheSoundReplaceTheWordGapsAndFillersStay() throws {
        let aligned = words([("The", 0, 200), ("um", 260, 500), ("harbour", 3_000, 3_600)])
        let fromWords = try XCTUnwrap(ShareCleanupDecisions.combined(aligned: aligned, acousticPauses: []))
        XCTAssertEqual(fromWords.decisions.map(\.kind), [.filler, .longPause])
        XCTAssertEqual(fromWords.cleanedTranscript, "The harbour")

        let heard = try XCTUnwrap(ShareCleanupDecisions.combined(aligned: aligned, acousticPauses: [pause(570, 2_930)]))
        XCTAssertEqual(heard.decisions.map(\.startMs), [220, 570], "the word gap's own pause is dropped, not added")
        XCTAssertEqual(heard.decisions.filter { $0.kind == .longPause }.map(\.id), ["p570"])
    }

    func testARestoredEditStaysInAndNothingLeftIsNil() {
        let aligned = words([("The", 0, 200), ("harbour", 3_000, 3_600)])
        XCTAssertNil(ShareCleanupDecisions.combined(aligned: aligned, acousticPauses: [pause(270, 2_930)], restored: ["p270"]))
        XCTAssertNil(ShareCleanupDecisions.combined(aligned: words([("The", 0, 200), ("harbour", 260, 700)]), acousticPauses: []))
    }

    /// The owner asked whether "like" goes. It doesn't, nor does "and".
    func testLikeAndAndAlwaysStay() {
        let aligned = words([("And", 0, 200), ("like", 260, 500), ("the", 560, 700), ("and", 760, 900), ("harbour", 960, 1_400)])
        XCTAssertNil(ShareCleanupDecisions.combined(aligned: aligned, acousticPauses: []))
    }

    // MARK: Offer

    func testTheOfferCountsOnlyWhatComesOutBetweenTheWords() {
        let table: [([InterjectionCleanupDecision], Bool, Bool, String)] = [
            ([], false, false, "nothing"),
            ([pause(0, 3_000), pause(9_000, 10_000)], false, false, "trimmed ends only"),
            ([pause(2_000, 2_240)], false, false, "too short to hear"),
            ([pause(2_000, 2_250)], false, true, "audible, not worth a card"),
            ([pause(2_000, 2_999)], false, true, "just under"),
            ([pause(2_000, 3_000)], true, true, "exactly a second"),
            ([pause(2_000, 2_600), pause(5_000, 5_500)], true, true, "two that add up"),
            ([pause(2_000, 4_000, accepted: false)], false, false, "put back"),
            ([pause(2_000, 3_000), pause(2_500, 3_200)], true, true, "overlapping, counted once")
        ]
        for (decisions, worth, audible, name) in table {
            let comparison = MarginPauseComparison(decisions: decisions, durationMs: 10_000)
            XCTAssertEqual(comparison.isWorthOffering, worth, name)
            XCTAssertEqual(comparison.isAudible, audible, name)
        }
        XCTAssertEqual(MarginPauseComparison(decisions: [pause(2_000, 3_000), pause(2_500, 3_200)], durationMs: 10_000).savedMs, 1_200)
    }

    func testTheOfferIsMadeOnceUntilAnsweredAndMayFollowTheFirstMargin() {
        let worth = MarginPauseComparison(decisions: [pause(2_000, 4_000)], durationMs: 10_000)
        let smooth = MarginPauseComparison(decisions: [], durationMs: 10_000)
        var history = MarginWayTipHistory()
        history.shown(.write, day: "1")
        XCTAssertTrue(history.offersPauses(worth, hasAnsweredShareQuestion: false), "today's other tip doesn't hold it back")
        XCTAssertFalse(history.offersPauses(smooth, hasAnsweredShareQuestion: false))
        XCTAssertFalse(history.offersPauses(worth, hasAnsweredShareQuestion: true), "the same question, already answered")

        for _ in 0..<MarginWayTipHistory.maximumShowings { history.shown(.hearPauses, day: "2") }
        XCTAssertFalse(history.offersPauses(worth, hasAnsweredShareQuestion: false), "three showings")
        var dismissed = MarginWayTipHistory()
        dismissed.retire(.hearPauses)
        XCTAssertFalse(dismissed.offersPauses(worth, hasAnsweredShareQuestion: false))
    }

    func testTheOrdinaryTipsNeverPickIt() {
        let everything = MarginWayTipContext(liveActivitiesOn: true, doublePressStillSkips: true, isPhone: true, watchAppReady: true)
        var history = MarginWayTipHistory()
        for tip in MarginWayTip.allCases where tip != .hearPauses { history.retire(tip) }
        XCTAssertNil(history.next(in: everything, day: "1"))
    }

    // MARK: Counts and words

    func testTheCountAgreesWithTheTwoLengthsOnScreen() {
        for duration in stride(from: 3_000, through: 20_000, by: 130) {
            for cut in stride(from: 1_000, through: 2_600, by: 170) {
                let comparison = MarginPauseComparison(decisions: [pause(200, 200 + cut)], durationMs: duration)
                let shown = MarginPauseComparison.seconds(duration) - MarginPauseComparison.seconds(comparison.cleanedDurationMs)
                XCTAssertEqual(comparison.savedSeconds, shown, "\(duration) - \(cut)")
            }
        }
        XCTAssertEqual(MarginPauseComparison.clock(14_400), "0:14")
        XCTAssertEqual(MarginPauseComparison.clock(65_000), "1:05")
    }

    func testTheResultLineClaimsOnlyWhatWasFound() {
        let um = InterjectionCleanupDecision(id: "u", kind: .filler, startMs: 6_000, endMs: 6_300, originalText: "um", accepted: true)
        let table: [([InterjectionCleanupDecision], String)] = [
            ([pause(2_000, 2_600)], "Under a second came out. Your own recording keeps it."),
            ([pause(2_000, 3_000)], "1 second came out. Your own recording keeps it."),
            ([pause(2_000, 7_000)], "5 seconds came out. Your own recording keeps them."),
            ([pause(2_000, 4_700), um], "3 seconds and 1 um came out. Your own recording keeps them.")
        ]
        for (decisions, line) in table {
            XCTAssertEqual(MarginPauseWords.result(.init(decisions: decisions, durationMs: 14_000)), line)
        }
        XCTAssertEqual(MarginPauseWords.result(.init(decisions: [pause(2_000, 7_000)], durationMs: 14_000), isPractice: true),
                       "5 seconds came out.", "a practice is deleted, so nothing keeps them")
        XCTAssertEqual(MarginPauseWords.picture(.init(decisions: [pause(2_000, 7_000)], durationMs: 14_000)),
                       "Your recording, 14 seconds. 5 seconds come out.")
    }

    // MARK: Picture

    func testBarsMarkEveryCutAndNothingElse() {
        let levels = (0..<500).map { (100..<200).contains($0) ? -60.0 : -12.0 } // 10 s, quiet from 2 s to 4 s
        let comparison = MarginPauseComparison(decisions: [pause(2_000, 4_000)], durationMs: 10_000)
        let bars = comparison.bars(levelsDB: levels, count: 50)
        XCTAssertEqual(bars.count, 50)
        XCTAssertEqual(bars.indices.filter { bars[$0].isCut }, Array(10..<20))
        XCTAssertLessThan(bars[15].height, 0.1)
        XCTAssertEqual(bars[5].height, 1, accuracy: 0.001)

        // 0.3 s in a two-minute recording: shorter than one bar, still drawn.
        let long = MarginPauseComparison(decisions: [pause(61_000, 61_300)], durationMs: 120_000)
        XCTAssertEqual(long.bars(levelsDB: levels, count: 50).filter(\.isCut).count, 1)
    }

    func testBarsSurviveOddRecordings() {
        let comparison = MarginPauseComparison(decisions: [pause(0, 500)], durationMs: 500)
        XCTAssertEqual(comparison.bars(levelsDB: [], count: 50), [])
        XCTAssertEqual(comparison.bars(levelsDB: [-20, -30], count: 50).count, 50, "fewer readings than bars")
        XCTAssertTrue(comparison.bars(levelsDB: Array(repeating: -120, count: 100), count: 10).allSatisfy { $0.height < 0.1 }, "silence draws low")
        XCTAssertEqual(MarginPauseComparison(decisions: [], durationMs: 0).bars(levelsDB: [-20], count: 5), [])
    }

    func testTheCleanedCopysPlaceSkipsTheCuts() {
        let comparison = MarginPauseComparison(decisions: [pause(2_000, 4_000), pause(6_000, 7_000)], durationMs: 10_000)
        XCTAssertEqual([0, 1_999, 2_000, 3_999, 4_000, 7_000, 9_000].map(comparison.originalMs(atCleanedMs:)),
                       [0, 1_999, 4_000, 5_999, 7_000, 10_000, 10_000])
    }

    // MARK: Which Margin the share screen plays

    func testTheShareScreenPicksTheMarginWithTheMostToTakeOut() {
        let smooth = words([("Good", 0, 300), ("point", 350, 700)])
        let short = words([("Well", 0, 300), ("yes", 1_500, 1_900)])
        let long = words([("I", 0, 300), ("wonder", 4_000, 4_600)])
        XCTAssertEqual(MarginPauseComparison.mostToTakeOut([smooth, short, long]), 2)
        XCTAssertNil(MarginPauseComparison.mostToTakeOut([smooth]))
        XCTAssertNil(MarginPauseComparison.mostToTakeOut([]))
    }
}
