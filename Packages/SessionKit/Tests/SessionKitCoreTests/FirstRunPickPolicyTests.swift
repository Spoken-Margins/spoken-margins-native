import XCTest
@testable import SessionKit

/// #5602: a fresh install opens on the pick screen; an existing Library, a follow, a Library that couldn't be opened,
/// or an upgrade that already saw the drawer never does.
final class FirstRunPickPolicyTests: XCTestCase {
    private let seeded: Set<String> = ["item-spoken-margins-overview", "guided-onboarding"]
    private let seededItems = ["item-spoken-margins-overview", "guided-onboarding"]

    private func owed(
        wasEmpty: Bool = true, ranBefore: Bool = false, items: [String]? = nil, follows: Int = 0, pickSeen: Bool = false,
        drawerSeen: Bool = false, heldBack: Bool = false, owedAfterFailure: Bool = false
    ) -> Bool {
        FirstRunPickPolicy.owed(
            libraryWasEmptyAtLaunch: wasEmpty, hasRunBefore: ranBefore, libraryItemIds: items ?? seededItems, seededItemIds: seeded,
            followedSourceCount: follows, pickSeen: pickSeen, drawerSeen: drawerSeen, heldBackByFriendFile: heldBack,
            owedAfterFailure: owedAfterFailure)
    }

    func testANewListenersLaunchOwesThePick() {
        // The Library is seeded before the policy runs, so a fresh install already holds the seeded items.
        XCTAssertTrue(owed())
    }

    func testALibraryThatWasNotEmptyAtLaunchNeverOwesThePick() {
        // An upgrade from before the drawer, even one holding only the seeded items, has been here before.
        XCTAssertFalse(owed(wasEmpty: false))
        XCTAssertFalse(owed(wasEmpty: false, items: ["item-spoken-margins-overview", "item-an-article"]))
    }

    func testALibraryThatCouldNotBeOpenedNeverOwesThePick() {
        // Bootstrap failed: libraryWasEmptyAtLaunch stays false and no items were read.
        XCTAssertFalse(owed(wasEmpty: false, items: []))
        XCTAssertFalse(owed(wasEmpty: false, items: [], owedAfterFailure: true))
    }

    func testAListenerWhoEmptiedTheirLibraryIsNotNew() {
        // Their store opens empty, like a fresh install's, but the install has been used.
        XCTAssertFalse(owed(wasEmpty: true, ranBefore: true))
        XCTAssertFalse(owed(wasEmpty: false, ranBefore: true, owedAfterFailure: true))
    }

    func testAFollowMeansNoPick() {
        XCTAssertFalse(owed(follows: 1))
        XCTAssertFalse(owed(follows: 1, owedAfterFailure: true))
    }

    func testAPickSeenOrSkippedIsNeverOwedAgain() {
        XCTAssertFalse(owed(pickSeen: true))
        XCTAssertFalse(owed(pickSeen: true, owedAfterFailure: true))
    }

    func testAnUpgradeThatSawTheDrawerHasSeenThePick() {
        XCTAssertFalse(owed(drawerSeen: true))
        XCTAssertFalse(owed(drawerSeen: true, owedAfterFailure: true))
    }

    func testAnUpgradeWhoseDrawerAFriendsFileHeldBackHasSpentThePick() {
        XCTAssertFalse(owed(heldBack: true))
    }

    func testAFriendsFileThatFailedOwesThePickOnTheNextLaunch() {
        XCTAssertTrue(owed(wasEmpty: false, owedAfterFailure: true))
    }

    func testAFailedFileStopsOwingThePickOnceTheListenerAddedSomething() {
        XCTAssertFalse(owed(wasEmpty: false, items: seededItems + ["item-shared-in"], owedAfterFailure: true))
    }
}
