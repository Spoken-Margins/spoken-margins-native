import XCTest
@testable import SessionKit

final class MarginWayTipsTests: XCTestCase {
    private let all = MarginWayTipContext(liveActivitiesOn: true, doublePressStillSkips: true, isPhone: true, watchAppReady: true)

    func testOneNewTipADayInOrder() {
        var history = MarginWayTipHistory()
        XCTAssertEqual(history.next(in: all, day: "1"), .write)
        history.shown(.write, day: "1")
        XCTAssertNil(history.next(in: all, day: "1"))
        XCTAssertEqual(history.next(in: all, day: "2"), .lockScreen, "an ignored tip gives the next one its turn")
    }

    func testARetiredTipNeverReturns() {
        var history = MarginWayTipHistory()
        history.retire(.write)
        for day in 1...40 {
            guard let tip = history.next(in: all, day: "\(day)") else { continue }
            XCTAssertNotEqual(tip, .write)
            history.shown(tip, day: "\(day)")
        }
        XCTAssertNil(history.next(in: all, day: "41"), "every other tip stops after three showings")
    }

    func testOnlyWaysThisPhoneHasAreOffered() {
        let none = MarginWayTipContext(liveActivitiesOn: false, doublePressStillSkips: false, isPhone: false, watchAppReady: false)
        var history = MarginWayTipHistory()
        XCTAssertEqual(history.next(in: none, day: "1"), .write)
        history.retire(.write)
        XCTAssertNil(history.next(in: none, day: "1"))
    }

    func testAControlStartCountsAsKnowingThatWay() {
        XCTAssertEqual(MarginWayTip.used(byCompactStartFrom: "now_playing_next_track"), .headphones)
        XCTAssertEqual(MarginWayTip.used(byCompactStartFrom: "compact_url"), .lockScreen)
        XCTAssertEqual(MarginWayTip.used(byCompactStartFrom: "locked_margin_intent"), .lockScreen)
        XCTAssertNil(MarginWayTip.used(byCompactStartFrom: "record_margin_intent"))
    }

    func testNoTipNamesSiri() {
        for tip in MarginWayTip.allCases {
            XCTAssertFalse((tip.words + tip.actionTitle).localizedCaseInsensitiveContains("siri"), tip.rawValue)
        }
    }

    func testHistorySurvivesStorage() throws {
        var history = MarginWayTipHistory()
        history.shown(.write, day: "1")
        history.retire(.watch)
        XCTAssertEqual(try JSONDecoder().decode(MarginWayTipHistory.self, from: JSONEncoder().encode(history)), history)
    }
}
