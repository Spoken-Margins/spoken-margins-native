import SessionKit
import XCTest
@testable import SpokenMarginsApp

/// #6809: the tip a saved Margin earns. Which tip and how often is SessionKit's (`MarginWayTipsTests`); this holds the
/// controller to what arms it, what clears it and what it remembers.
@MainActor
final class MarginWayTipTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""
    private var day = "1"
    private let context = MarginWayTipContext(liveActivitiesOn: true, doublePressStillSkips: true, isPhone: true,
                                              watchAppReady: false)

    override func setUp() async throws {
        try await super.setUp()
        suite = "MarginWayTipTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    private func controller() -> MarginWayTipController {
        MarginWayTipController(defaults: defaults, day: { self.day })
    }

    func testTheFirstMarginEarnsNoTipAndTheNextDoes() {
        let tips = controller()
        tips.marginSaved(hadSavedBefore: false)
        tips.present(in: context)
        XCTAssertNil(tips.current)
        tips.marginSaved(hadSavedBefore: true)
        tips.present(in: context)
        XCTAssertEqual(tips.current, .write)
    }

    func testADismissedTipStaysDismissedAtTheNextLaunch() {
        let tips = controller()
        tips.marginSaved(hadSavedBefore: true)
        tips.present(in: context)
        tips.dismiss()
        XCTAssertNil(tips.current)
        day = "2"
        let relaunched = controller()
        relaunched.marginSaved(hadSavedBefore: true)
        relaunched.present(in: context)
        XCTAssertEqual(relaunched.current, .lockScreen)
    }

    func testUsingTheWayClearsItsTip() {
        let tips = controller()
        tips.marginSaved(hadSavedBefore: true)
        tips.present(in: context)
        tips.used(.write)
        XCTAssertNil(tips.current)
        day = "2"
        tips.marginSaved(hadSavedBefore: true)
        tips.present(in: context)
        XCTAssertNotEqual(tips.current, .write)
    }

    func testARecordingTakesTheCardAwayWithoutRetiringIt() {
        let tips = controller()
        tips.marginSaved(hadSavedBefore: true)
        tips.present(in: context)
        tips.leave()
        XCTAssertNil(tips.current)
        for next in ["2", "3", "4", "5"] where tips.current != .write {
            day = next
            tips.marginSaved(hadSavedBefore: true)
            tips.present(in: context)
            if tips.current != .write { tips.leave() }
        }
        XCTAssertEqual(tips.current, .write)
    }

    func testADayIsTheListenersOwnNotUTCs() throws {
        let california = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        // 15:50 and 16:10 on 22 December in California, either side of UTC midnight.
        let before = Date(timeIntervalSince1970: 1_797_983_400)
        let after = before.addingTimeInterval(20 * 60)
        XCTAssertEqual(MarginWayTipController.localDay(before, in: california),
                       MarginWayTipController.localDay(after, in: california))
        XCTAssertNotEqual(MarginWayTipController.localDay(before, in: .gmt),
                          MarginWayTipController.localDay(after, in: .gmt))
    }

    func testThePageNamesTheFourKinds() {
        XCTAssertEqual(MarginKindsPicture.Kind.allCases.map(\.title), ["Say it", "Write it", "Picture it", "Mark it"])
    }
}
