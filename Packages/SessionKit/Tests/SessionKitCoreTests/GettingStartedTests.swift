import XCTest
@testable import SessionKit

/// #5836, #5873: the Getting started rows. Each test fails if a done action leaves its row open, a row lingers after
/// it was shown ticked, or a dismissed section returns.
final class GettingStartedTests: XCTestCase {
    func testOrderFollowsPick() {
        XCTAssertEqual(GettingStarted.rows(pickedTile: .article), [.margin, .pauses, .safari, .follow])
        XCTAssertEqual(GettingStarted.rows(pickedTile: .podcast), [.margin, .pauses, .follow, .safari])
        XCTAssertEqual(GettingStarted.rows(pickedTile: .document), [.margin, .pauses, .follow, .safari])
        XCTAssertEqual(GettingStarted.rows(pickedTile: .howItWorks), [.margin, .pauses, .follow, .safari])
        XCTAssertEqual(GettingStarted.rows(pickedTile: nil), [.margin, .pauses, .follow, .safari], "Skip or a friend's file")
    }

    func testTicks() {
        XCTAssertEqual(GettingStarted.ticks(heardFirstMargin: false, ownMarginCount: 0, followCount: 0, savedFromShareSheet: false, heardPausesGone: false), [])
        XCTAssertEqual(GettingStarted.ticks(heardFirstMargin: true, ownMarginCount: 0, followCount: 0, savedFromShareSheet: false, heardPausesGone: false), [.margin])
        XCTAssertEqual(GettingStarted.ticks(heardFirstMargin: false, ownMarginCount: 1, followCount: 0, savedFromShareSheet: false, heardPausesGone: false), [.margin],
                       "a saved Margin ticks the row even before it is heard")
        XCTAssertEqual(GettingStarted.ticks(heardFirstMargin: false, ownMarginCount: 0, followCount: 1, savedFromShareSheet: false, heardPausesGone: false), [.follow],
                       "a podcast pick already followed its show")
        XCTAssertEqual(GettingStarted.ticks(heardFirstMargin: false, ownMarginCount: 0, followCount: 0, savedFromShareSheet: true, heardPausesGone: false), [.safari])
        XCTAssertEqual(GettingStarted.ticks(heardFirstMargin: false, ownMarginCount: 0, followCount: 0, savedFromShareSheet: false, heardPausesGone: true), [.pauses])
        XCTAssertEqual(GettingStarted.ticks(heardFirstMargin: true, ownMarginCount: 2, followCount: 3, savedFromShareSheet: true, heardPausesGone: true), Set(GettingStarted.Row.allCases))
    }

    /// A row shows ticked on the first appearance after it ticked, and is gone from the next.
    func testATickedRowShowsOnceThenLeaves() {
        let order = GettingStarted.rows(pickedTile: .podcast)
        var shown: Set<GettingStarted.Row> = []
        // Appearance 1: nothing done.
        XCTAssertEqual(GettingStarted.visibleRows(order: order, ticks: [], shownTickedOnce: shown), [.margin, .pauses, .follow, .safari])
        shown = GettingStarted.shownTickedAfterAppearance(previous: shown, ticks: [])
        // Appearance 2: the Margin is heard: it shows, ticked.
        XCTAssertEqual(GettingStarted.visibleRows(order: order, ticks: [.margin], shownTickedOnce: shown), [.margin, .pauses, .follow, .safari])
        shown = GettingStarted.shownTickedAfterAppearance(previous: shown, ticks: [.margin])
        // Appearance 3: gone.
        XCTAssertEqual(GettingStarted.visibleRows(order: order, ticks: [.margin], shownTickedOnce: shown), [.pauses, .follow, .safari])
        XCTAssertEqual(GettingStarted.openRows(order: order, ticks: [.margin]), [.pauses, .follow, .safari])
    }

    /// Audit on 4a0580f: on a cold launch the counts are read after the first draw, so a done row reads unticked for a
    /// moment. A row already shown ticked must stay gone, in the Library and in Help.
    func testARowThatLeftNeverComesBackWhenItsTickReadsLate() {
        let order = GettingStarted.rows(pickedTile: nil)
        let shown: Set<GettingStarted.Row> = [.margin]
        XCTAssertEqual(GettingStarted.visibleRows(order: order, ticks: [], shownTickedOnce: shown), [.pauses, .follow, .safari])
        XCTAssertEqual(GettingStarted.openRows(order: order, ticks: [], shownTickedOnce: shown), [.pauses, .follow, .safari])
        let appearance = GettingStarted.appearance(eligible: true, dismissed: false, order: order, ticks: [], shownTickedOnce: shown)
        XCTAssertEqual(appearance.rows, [.pauses, .follow, .safari])
        XCTAssertEqual(appearance.shownTicked, shown, "an untick never removes a row from the shown set")
    }

    /// #5966: a follow made in the catalog drawer over the Library ticks its row while the Library is still on screen.
    /// The row is stored as shown at the tick, so it is gone from the very next appearance, not the one after. The
    /// visit's rows don't change: a second tick in the same visit keeps the first ticked row drawn (audit on PR #6236,
    /// where working the appearance out again dropped it).
    func testARowTickedDuringAnAppearanceIsGoneFromTheNextOne() {
        let order = GettingStarted.rows(pickedTile: nil)
        let opened = GettingStarted.appearance(eligible: true, dismissed: false, order: order, ticks: [], shownTickedOnce: [])
        XCTAssertEqual(opened.rows, [.margin, .pauses, .follow, .safari])
        XCTAssertEqual(opened.shownTicked, [])

        let firstTick = GettingStarted.shownTickedDuringAppearance(drawnRows: opened.rows, previous: opened.shownTicked, ticks: [.follow])
        XCTAssertEqual(firstTick, [.follow])
        let secondTick = GettingStarted.shownTickedDuringAppearance(drawnRows: opened.rows, previous: firstTick, ticks: [.follow, .margin])
        XCTAssertEqual(secondTick, [.follow, .margin])

        let nextVisit = GettingStarted.appearance(
            eligible: true, dismissed: false, order: order, ticks: [.follow, .margin], shownTickedOnce: secondTick)
        XCTAssertEqual(nextVisit.rows, [.pauses, .safari], "one visit with each row ticked, never two")
    }

    /// A row the visit doesn't draw (gone already, or never placed) isn't marked by a tick during the visit.
    func testATickDuringAVisitMarksOnlyDrawnRows() {
        XCTAssertEqual(GettingStarted.shownTickedDuringAppearance(drawnRows: [.follow, .safari], previous: [.margin], ticks: [.safari]),
                       [.margin, .safari])
        XCTAssertEqual(GettingStarted.shownTickedDuringAppearance(drawnRows: [.follow], previous: [], ticks: [.safari]), [])
    }

    func testIsVisible() {
        XCTAssertTrue(GettingStarted.isVisible(eligible: true, dismissed: false, visibleRows: [.margin]))
        XCTAssertFalse(GettingStarted.isVisible(eligible: true, dismissed: true, visibleRows: [.margin]), "a dismissed section stays dismissed")
        XCTAssertFalse(GettingStarted.isVisible(eligible: true, dismissed: false, visibleRows: []), "the last row took the section")
        XCTAssertFalse(GettingStarted.isVisible(eligible: false, dismissed: false, visibleRows: [.margin]), "existing installs keep the strip")
    }

    /// The audit on PR #5962: once every row had shown ticked, the Library still placed the section, an empty List cell.
    /// An appearance with no row to draw draws no section, and one that draws nothing marks nothing shown.
    func testAnAppearanceWithNoRowLeftDrawsNoSection() {
        let order = GettingStarted.rows(pickedTile: nil)
        let all = Set(GettingStarted.Row.allCases)
        let lastTicks = GettingStarted.appearance(eligible: true, dismissed: false, order: order, ticks: all, shownTickedOnce: [.margin, .pauses, .follow])
        XCTAssertEqual(lastTicks.rows, [.safari], "the last row shows ticked once")
        XCTAssertTrue(lastTicks.drawsSection)
        XCTAssertEqual(lastTicks.shownTicked, all)

        let afterLast = GettingStarted.appearance(eligible: true, dismissed: false, order: order, ticks: all, shownTickedOnce: lastTicks.shownTicked)
        XCTAssertEqual(afterLast.rows, [])
        XCTAssertFalse(afterLast.drawsSection, "the last row took the section, so no blank cell is placed")

        let dismissed = GettingStarted.appearance(eligible: true, dismissed: true, order: order, ticks: [.margin], shownTickedOnce: [])
        XCTAssertFalse(dismissed.drawsSection)
        XCTAssertEqual(dismissed.shownTicked, [], "a hidden section marks no tick as shown")
        let existingInstall = GettingStarted.appearance(eligible: false, dismissed: false, order: order, ticks: [.margin], shownTickedOnce: [])
        XCTAssertFalse(existingInstall.drawsSection)
        XCTAssertEqual(existingInstall.shownTicked, [])
    }

    func testWordsAndStoredNames() {
        XCTAssertEqual(GettingStarted.Row.allCases.map(\.title), ["Make your first Margin", "Hear your pauses disappear", "Follow a show you like", "Save pages from Safari"])
        XCTAssertEqual(GettingStarted.Row.allCases.map(\.buttonTitle), ["Try it", "Try it", "Browse", "Set up"])
        XCTAssertEqual(GettingStarted.Row.allCases.map(\.accessibilityIdentifier),
                       ["library.gettingStarted.margin", "library.gettingStarted.pauses", "library.gettingStarted.follow", "library.gettingStarted.safari"])
        XCTAssertEqual(GettingStarted.rows(stored: ["follow", "nope", "margin"]), [.follow, .margin])
        XCTAssertEqual(GettingStarted.headerAccessibilityLabel(openCount: 2), "Getting started, 2 left")
    }
}
