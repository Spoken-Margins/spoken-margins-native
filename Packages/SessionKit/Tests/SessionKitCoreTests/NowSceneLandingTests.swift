import XCTest
@testable import SessionKit

/// When Now scrolls again for a playing sentence its own scroll missed (#7055). The rows' places are from the hosted run
/// that measured the misses: a page 380 points high.
final class NowSceneLandingTests: XCTestCase {
    private func reading(moving: Bool = false, _ onScreen: Set<Int> = [1], top: Double? = nil, bottom: Double? = nil,
                         page: Double = 380) -> NowSceneLanding.Reading {
        let row = top.flatMap { top in bottom.map { NowSceneLanding.Row(top: top, bottom: $0) } }
        return NowSceneLanding.Reading(isMoving: moving, onScreen: onScreen, row: row, pageHeight: page)
    }

    func testARowIsInViewWhenHalfOfItOrHalfThePageShows() {
        let cases: [(top: Double, bottom: Double, inView: Bool, what: String)] = [
            (100, 200, true, "in the middle"),
            (0, 380, true, "exactly the page"),
            (-98, 8, false, "only its last line under the top bar"),
            (385, 492, false, "just under the bottom edge"),
            (834, 878, false, "a page below"),
            (-900, -800, false, "above"),
            (-50, 50, true, "half above the top"),
            (-51, 49, false, "more than half above the top"),
            (330, 430, true, "half below the bottom"),
            (-300, 900, true, "a sentence longer than the page"),
            (300, 1500, false, "a long sentence with only its first lines at the bottom"),
        ]
        for row in cases {
            XCTAssertEqual(NowSceneLanding.Row(top: row.top, bottom: row.bottom).isInView(pageHeight: 380), row.inView, row.what)
        }
        XCTAssertFalse(NowSceneLanding.Row(top: 0, bottom: 0).isInView(pageHeight: 380), "a row with no height")
        XCTAssertFalse(NowSceneLanding.Row(top: 0, bottom: 50).isInView(pageHeight: 0), "a page with no room")
    }

    func testALandedScrollIsLeftAlone() {
        var landing = NowSceneLanding()
        XCTAssertEqual(landing.next(reading(moving: true)), .lookAgain)
        XCTAssertEqual(landing.next(reading(top: 100, bottom: 200)), .lookAgain)
        XCTAssertEqual(landing.next(reading(top: 100, bottom: 200)), .done)
        XCTAssertEqual(landing.tries, 0)
    }

    func testAMissIsScrolledAgainOnlyOnceThePageIsAtRest() {
        var landing = NowSceneLanding()
        XCTAssertEqual(landing.next(reading([1])), .lookAgain)
        XCTAssertEqual(landing.next(reading([2])), .lookAgain, "other sentences came on screen: it still moves")
        XCTAssertEqual(landing.next(reading(moving: true, [2])), .lookAgain)
        XCTAssertEqual(landing.next(reading([2])), .lookAgain, "the first look after it stopped")
        XCTAssertEqual(landing.next(reading([2])), .scrollAgain)
        XCTAssertEqual(landing.next(reading([3], top: 100, bottom: 200)), .lookAgain)
        XCTAssertEqual(landing.next(reading([3], top: 100, bottom: 200)), .done)
    }

    func testItGivesUpAfterAFewTries() {
        for tries in [1, NowSceneLanding.usualTries] {
            XCTAssertEqual(scrollsBeforeGivingUp(NowSceneLanding(maximumTries: tries)), tries)
        }
    }

    private func scrollsBeforeGivingUp(_ start: NowSceneLanding) -> Int? {
        var landing = start
        var scrolls = 0
        for _ in 0..<100 {
            switch landing.next(reading(top: 834, bottom: 878)) {
            case .lookAgain: continue
            case .scrollAgain: scrolls += 1
            case .done: return scrolls
            }
        }
        return nil
    }

    /// #7101: the note a Margins tap asked for must rest at the top, or as near as the list's end lets it.
    func testAtTopLandsOnlyAtTheTopOrAtTheListsEnd() {
        func step(top: Double, bottom: Double, isAtEnd: Bool = false) -> NowSceneLanding.Step {
            var landing = NowSceneLanding(goal: .atTop)
            let reading = NowSceneLanding.Reading(
                isMoving: false, onScreen: [], row: .init(top: top, bottom: bottom), pageHeight: 300, isAtEnd: isAtEnd)
            _ = landing.next(reading)
            return landing.next(reading)
        }
        XCTAssertEqual(step(top: 1, bottom: 90), .done)
        XCTAssertEqual(step(top: 120, bottom: 210), .scrollAgain, "mid-list, though in view")
        XCTAssertEqual(step(top: -30, bottom: 60), .scrollAgain, "its top is cut")
        XCTAssertEqual(step(top: 0, bottom: 800), .done, "taller than the page")
        XCTAssertEqual(step(top: 200, bottom: 290, isAtEnd: true), .done, "the list's end")
        XCTAssertEqual(step(top: -30, bottom: 60, isAtEnd: true), .scrollAgain, "cut even at the end")
    }
}
