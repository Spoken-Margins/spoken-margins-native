import XCTest
@testable import SessionKit

/// #5873: who enters the first session, when it ends, and which tools it holds back. Each test fails if an expert tool
/// shows on a fresh install, or stays hidden from a listener who has what it needs.
final class FirstSessionTests: XCTestCase {
    private let day1 = "2026-12-08"
    private let day2 = "2026-12-09"

    private func isOn(
        eligible: Bool = true, ended: Bool = false, heard: Bool = false, savedBefore: Bool = false,
        firstDay: String? = "2026-12-08", today: String = "2026-12-08", storeOpened: Bool = true
    ) -> Bool {
        FirstSession.isOn(eligible: eligible, ended: ended, heardFirstMargin: heard, ownMarginSavedBeforeThisLaunch: savedBefore,
                          firstLaunchDay: firstDay, today: today, storeOpened: storeOpened)
    }

    func testOnlyANewInstallIsEligible() {
        XCTAssertTrue(FirstSession.isEligible(libraryWasEmptyAtLaunch: true, hasRunBefore: false))
        XCTAssertFalse(FirstSession.isEligible(libraryWasEmptyAtLaunch: false, hasRunBefore: false), "a Library already there")
        XCTAssertFalse(FirstSession.isEligible(libraryWasEmptyAtLaunch: true, hasRunBefore: true), "emptied, but used before")
    }

    func testNoFlagNeverFirstSession() {
        XCTAssertFalse(isOn(eligible: false), "the owner and every tester: no flag, no first session")
        for tool in FirstSession.RevealedTool.allCases where tool != .marginsExportMenu {
            XCTAssertTrue(FirstSession.shows(tool, isOn: isOn(eligible: false), ownMarginCount: 0), "\(tool)")
        }
    }

    func testAFreshInstallHoldsBackEveryExpertTool() {
        let on = isOn()
        XCTAssertTrue(on)
        for tool in FirstSession.RevealedTool.allCases {
            XCTAssertFalse(FirstSession.shows(tool, isOn: on, ownMarginCount: 0), "\(tool) shows on a fresh install")
        }
    }

    func testEndsWhenTheFirstMarginIsHeard() {
        let on = isOn(heard: true)
        XCTAssertFalse(on)
        for tool in FirstSession.RevealedTool.allCases where tool != .marginsExportMenu {
            XCTAssertTrue(FirstSession.shows(tool, isOn: on, ownMarginCount: 1), "\(tool) is back once the Margin is heard")
        }
    }

    func testEndsAtNextLaunchAfterSave() {
        XCTAssertTrue(isOn(savedBefore: false), "a save this launch, not yet heard: still on")
        XCTAssertFalse(isOn(savedBefore: true), "the next launch after a save ends it")
    }

    func testEndsOnALaterDay() {
        XCTAssertTrue(isOn(firstDay: day1, today: day1))
        XCTAssertFalse(isOn(firstDay: day1, today: day2), "never made a Margin: over the next day")
        XCTAssertTrue(isOn(firstDay: nil, today: day2), "no stored day reads as today")
    }

    func testOnceEndedItStaysEnded() {
        XCTAssertFalse(isOn(ended: true), "Margins deleted later don't bring it back")
    }

    func testAStoreThatFailedToOpenHidesNothing() {
        XCTAssertFalse(isOn(storeOpened: false))
    }

    /// The Export menu reads the unfiltered own-Margin count on every install, never the session.
    func testExportReadsUnfilteredCount() {
        XCTAssertFalse(FirstSession.shows(.marginsExportMenu, isOn: false, ownMarginCount: 0), "nothing to export")
        XCTAssertTrue(FirstSession.shows(.marginsExportMenu, isOn: false, ownMarginCount: 3), "the owner with Margins")
        XCTAssertTrue(FirstSession.shows(.marginsExportMenu, isOn: true, ownMarginCount: 1), "a saved Margin in the session")
    }

    func testDayStampIsTheLocalCalendarDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        // 2026-12-09 03:30 UTC is still 2026-12-08 in New York.
        let date = Date(timeIntervalSince1970: 1_796_787_000)
        XCTAssertEqual(FirstSession.dayStamp(date, calendar: calendar), "2026-12-08")
        calendar.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(FirstSession.dayStamp(date, calendar: calendar), "2026-12-09")
    }

    /// The Add sheet's first-session tiles: the two podcast ways in, then Import from Files; the rest come back after.
    func testAddSheetShowsThreeTilesInTheFirstSession() {
        XCTAssertEqual(AddSourcePresentation.tiles(canSearchPodcasts: true, firstSession: true), [.linkOrPodcast, .findPodcast, .importFromFiles])
        XCTAssertEqual(AddSourcePresentation.tiles(canSearchPodcasts: false, firstSession: true), [.linkOrPodcast, .importFromFiles])
        XCTAssertEqual(AddSourcePresentation.tiles(canSearchPodcasts: true, firstSession: false), AddSourcePresentation.tiles)
        for hidden in [AddSourceTile.quickFolder, .liveSession, .spokenNote, .pastedText] {
            XCTAssertFalse(AddSourcePresentation.tiles(canSearchPodcasts: true, firstSession: true).contains(hidden), "\(hidden)")
        }
        XCTAssertEqual(AddSourceTile.importFromFiles.detail(firstSession: true), "A document, book, audiobook or Margins packet")
        XCTAssertEqual(AddSourceTile.importFromFiles.detail(firstSession: false), AddSourceTile.importFromFiles.detail)
        XCTAssertEqual(AddSourceTile.linkOrPodcast.detail(firstSession: true), AddSourceTile.linkOrPodcast.detail)
    }
}
