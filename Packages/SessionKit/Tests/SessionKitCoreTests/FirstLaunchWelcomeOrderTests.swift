import XCTest
@testable import SessionKit

/// #3291 done-when 4: on a first launch opened from a friend's file, the friend's item comes before the favourites
/// drawer and the Welcome article it plays.
final class FirstLaunchWelcomeOrderTests: XCTestCase {
    typealias Order = FirstLaunchWelcomeOrder

    func testAFreshInstallWithNoFileOpensTheDrawerOnceTheLaunchSettles() {
        var order = Order(drawerOwed: true)
        XCTAssertEqual(order.moved(to: .library), .none, "not before the launch has settled: a file may be on its way")
        XCTAssertEqual(order.settle(at: .library), .presentDrawer)
        XCTAssertEqual(order.phase, .drawerShowing)
        order.drawerClosed()
        XCTAssertEqual(order.moved(to: .library), .none, "once")
    }

    func testAFileOpenedWithTheAppComesFirstAndTheDrawerWaitsForTheLibrary() {
        var order = Order(drawerOwed: true)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .none)
        XCTAssertTrue(order.defersDrawer)
        XCTAssertEqual(order.settle(at: .library), .none, "the friend's item hasn't opened yet")
        XCTAssertEqual(order.moved(to: .elsewhere), .none, "the import review is up")
        XCTAssertEqual(order.moved(to: .library), .none)
        order.friendItemOpened()
        XCTAssertEqual(order.moved(to: .item), .none, "the friend's item opened")
        XCTAssertEqual(order.moved(to: .elsewhere), .none, "playing it")
        XCTAssertEqual(order.moved(to: .item), .none)
        XCTAssertEqual(order.moved(to: .library), .presentDrawer, "back on the Library")
        XCTAssertFalse(order.defersDrawer)
    }

    func testAFileThatArrivesAfterTheDrawerOpenedTakesItsPlace() {
        var order = Order(drawerOwed: true)
        XCTAssertEqual(order.settle(at: .library), .presentDrawer)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .withdrawDrawer)
        XCTAssertEqual(order.phase, .waitingForFriendItem)
        order.friendItemOpened()
        XCTAssertEqual(order.moved(to: .item), .none)
        XCTAssertEqual(order.moved(to: .library), .presentDrawer)
    }

    func testADrawerTheListenerHasPickedInStaysWhenAFileArrives() {
        var order = Order(drawerOwed: true)
        _ = order.settle(at: .library)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: true), .none)
        XCTAssertEqual(order.phase, .drawerShowing)
        order.drawerClosed()
        XCTAssertEqual(order.moved(to: .library), .none)
    }

    func testAFileWhoseItemNeverOpensLeavesTheDrawerOwedToTheNextLaunch() {
        var order = Order(drawerOwed: true)
        _ = order.friendFileArrived(drawerHasPicks: false)
        XCTAssertEqual(order.settle(at: .library), .none, "refused or cancelled: no item opened")
        XCTAssertTrue(order.defersDrawer, "the app keeps this for the next launch")
        XCTAssertTrue(Order.drawerOwed(libraryWasEmptyAtLaunch: false, deferredFromEarlierLaunch: true, hasSeenDrawer: false, followedSourceCount: 0),
                      "the friend's item made the Library non-empty; the drawer is still owed")
    }

    func testTheDrawerWaitsForTheLibraryNotAnItemOrASheet() {
        var order = Order(drawerOwed: true)
        XCTAssertEqual(order.settle(at: .item), .none)
        XCTAssertEqual(order.moved(to: .elsewhere), .none)
        XCTAssertEqual(order.moved(to: .library), .presentDrawer)
    }

    func testALaunchThatDoesntOweTheDrawerIgnoresFiles() {
        var order = Order(drawerOwed: false)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .none)
        XCTAssertFalse(order.defersDrawer, "an upgraded Library's friend's file owes nothing to a later launch")
        XCTAssertEqual(order.settle(at: .library), .none)
        XCTAssertEqual(order.moved(to: .item), .none)
        XCTAssertEqual(order.moved(to: .library), .none)
    }

    func testASecondFileWhileWaitingChangesNothing() {
        var order = Order(drawerOwed: true)
        _ = order.friendFileArrived(drawerHasPicks: false)
        order.friendItemOpened()
        _ = order.moved(to: .item)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .none)
        XCTAssertEqual(order.phase, .waitingForLibrary)
    }

    func testWhoIsOwedTheDrawer() {
        XCTAssertTrue(Order.drawerOwed(libraryWasEmptyAtLaunch: true, deferredFromEarlierLaunch: false, hasSeenDrawer: false, followedSourceCount: 0))
        XCTAssertFalse(Order.drawerOwed(libraryWasEmptyAtLaunch: false, deferredFromEarlierLaunch: false, hasSeenDrawer: false, followedSourceCount: 0), "upgraded Library")
        XCTAssertFalse(Order.drawerOwed(libraryWasEmptyAtLaunch: true, deferredFromEarlierLaunch: true, hasSeenDrawer: true, followedSourceCount: 0), "once")
        XCTAssertFalse(Order.drawerOwed(libraryWasEmptyAtLaunch: false, deferredFromEarlierLaunch: true, hasSeenDrawer: false, followedSourceCount: 1), "already following")
    }

    // MARK: Held back by a friend's file (#3795, #3796)

    func testAFreshInstallWithNoFileMayPlayTheWelcomeSampleOnClose() {
        var order = Order(drawerOwed: true)
        XCTAssertTrue(order.playsWelcomeSampleOnClose)
        XCTAssertEqual(order.settle(at: .library), .presentDrawer)
        XCTAssertTrue(order.playsWelcomeSampleOnClose, "J11: Done with nothing picked still plays the Welcome sample")
        XCTAssertFalse(order.wasHeldBack)
    }

    func testAFileThatHeldTheDrawerBackStopsTheWelcomeSampleEvenOnceTheDrawerShows() {
        var order = Order(drawerOwed: true)
        _ = order.friendFileArrived(drawerHasPicks: false)
        XCTAssertFalse(order.playsWelcomeSampleOnClose)
        _ = order.settle(at: .library)
        order.friendItemOpened()
        _ = order.moved(to: .item)
        XCTAssertEqual(order.moved(to: .library), .presentDrawer)
        XCTAssertFalse(order.playsWelcomeSampleOnClose, "same launch: the held-back state survives the drawer opening")
        order.drawerClosed()
        XCTAssertFalse(order.playsWelcomeSampleOnClose)
    }

    func testAFileThatWithdrewTheDrawerCountsAsHeldBack() {
        var order = Order(drawerOwed: true)
        XCTAssertEqual(order.settle(at: .library), .presentDrawer)
        XCTAssertTrue(order.playsWelcomeSampleOnClose)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .withdrawDrawer)
        XCTAssertFalse(order.playsWelcomeSampleOnClose)
        order.friendItemOpened()
        XCTAssertEqual(order.moved(to: .item), .none)
        XCTAssertEqual(order.moved(to: .library), .presentDrawer, "the drawer still returns after the friend's item")
    }

    func testADrawerTheListenerAlreadyPickedInIsNotHeldBack() {
        var order = Order(drawerOwed: true)
        XCTAssertEqual(order.settle(at: .library), .presentDrawer)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: true), .none)
        XCTAssertTrue(order.playsWelcomeSampleOnClose, "the picks play; the friend's item is handled by the drawer's own guard")
    }

    func testADrawerOwedFromAnEarlierLaunchCountsAsHeldBack() {
        var order = Order(drawerOwed: true, owedFromEarlierLaunch: true)
        XCTAssertTrue(order.wasHeldBack)
        XCTAssertFalse(order.playsWelcomeSampleOnClose)
        XCTAssertEqual(order.settle(at: .library), .presentDrawer)
        XCTAssertFalse(order.playsWelcomeSampleOnClose)
    }

    func testALeftoverEarlierLaunchFlagMeansNothingWhenTheDrawerIsNotOwed() {
        let order = Order(drawerOwed: false, owedFromEarlierLaunch: true)
        XCTAssertFalse(order.wasHeldBack)
        XCTAssertTrue(order.playsWelcomeSampleOnClose)
    }

    // MARK: #3801: a friend's link or file that fails brings the drawer back

    func testAFailedLinkOnTheLibraryBringsTheDrawerBackAtOnce() {
        var order = Order(drawerOwed: true)
        XCTAssertEqual(order.settle(at: .library), .presentDrawer)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .withdrawDrawer)
        XCTAssertFalse(order.playsWelcomeSampleOnClose, "held back while the file was on its way")

        XCTAssertEqual(order.friendFileFailed(place: .library), .presentDrawer)

        XCTAssertEqual(order.phase, .drawerShowing)
        XCTAssertTrue(order.playsWelcomeSampleOnClose, "nothing from the friend is here, so Done plays the Welcome sample as on any first launch")
        XCTAssertFalse(order.defersDrawer)
        order.drawerClosed()
        XCTAssertEqual(order.moved(to: .library), .none, "once")
    }

    func testAFailedLinkAwayFromTheLibraryOwesTheDrawerToTheNextTimeTheListenerIsThere() {
        var order = Order(drawerOwed: true)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .none, "the link arrived with the launch")
        XCTAssertEqual(order.settle(at: .elsewhere), .none)

        XCTAssertEqual(order.friendFileFailed(place: .elsewhere), .none)

        XCTAssertEqual(order.phase, .owed)
        XCTAssertTrue(order.playsWelcomeSampleOnClose)
        XCTAssertEqual(order.moved(to: .item), .none)
        XCTAssertEqual(order.moved(to: .library), .presentDrawer)
        XCTAssertEqual(order.phase, .drawerShowing)
    }

    /// The audit on PR #4597: a failure closed away from the Library, then the app killed before the Library, must not
    /// make the next launch's drawer a held-back one. No friend's item came of it, so Done with nothing picked plays the
    /// Welcome sample there too.
    func testAFailedLinkClosedAwayFromTheLibraryCarriesTheDrawerOwedButNotHeldBack() {
        var order = Order(drawerOwed: true)
        XCTAssertEqual(order.settle(at: .elsewhere), .none)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .none)
        XCTAssertEqual(order.carry, .drawerHeldBack, "while the friend's file is on its way")

        XCTAssertEqual(order.friendFileFailed(place: .elsewhere), .none)
        XCTAssertEqual(order.carry, .drawerOwed)

        // The next launch: the Library is no longer empty (the Welcome sample is in it), so only the carry owes the drawer.
        let carried = order.carry
        var next = Order(
            drawerOwed: Order.drawerOwed(libraryWasEmptyAtLaunch: false, deferredFromEarlierLaunch: carried != .nothing,
                                         hasSeenDrawer: false, followedSourceCount: 0),
            owedFromEarlierLaunch: carried == .drawerHeldBack,
            owedAfterEarlierFailure: carried == .drawerOwed
        )
        XCTAssertEqual(next.phase, .owed)
        XCTAssertTrue(next.playsWelcomeSampleOnClose)
        XCTAssertEqual(next.carry, .drawerOwed, "a second kill before the Library still owes it")
        XCTAssertEqual(next.settle(at: .library), .presentDrawer)
        XCTAssertEqual(next.carry, .nothing, "spent as it opens")
    }

    func testAnEarlierLaunchsHoldIsCarriedUntilTheDrawerShows() {
        var order = Order(drawerOwed: true, owedFromEarlierLaunch: true)
        XCTAssertEqual(order.carry, .drawerHeldBack)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .none)
        XCTAssertEqual(order.friendFileFailed(place: .elsewhere), .none)
        XCTAssertEqual(order.carry, .drawerHeldBack, "the earlier friend's item is still in the Library")
        XCTAssertEqual(Order(drawerOwed: true).carry, .nothing, "a fresh install's own drawer is not carried")
    }

    func testAFailedLinkDoesNotUndoAnEarlierLaunchsHold() {
        var order = Order(drawerOwed: true, owedFromEarlierLaunch: true)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .none)
        XCTAssertEqual(order.settle(at: .library), .none)

        XCTAssertEqual(order.friendFileFailed(place: .library), .presentDrawer)

        XCTAssertFalse(order.playsWelcomeSampleOnClose, "the friend's item from the earlier launch is in the Library")
    }

    func testAFailureBeforeTheLaunchSettlesWaitsForItToSettle() {
        var order = Order(drawerOwed: true)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .none)

        XCTAssertEqual(order.friendFileFailed(place: .library), .none, "a second file may still be on its way")

        XCTAssertEqual(order.phase, .owed)
        XCTAssertEqual(order.settle(at: .library), .presentDrawer)
    }

    func testAFailureWithTheDrawerNeverWithdrawnChangesNothing() {
        var picks = Order(drawerOwed: true)
        XCTAssertEqual(picks.settle(at: .library), .presentDrawer)
        XCTAssertEqual(picks.friendFileArrived(drawerHasPicks: true), .none, "the picks keep the drawer open")
        let before = picks
        XCTAssertEqual(picks.friendFileFailed(place: .library), .none)
        XCTAssertEqual(picks, before)

        var notOwed = Order(drawerOwed: false)
        XCTAssertEqual(notOwed.friendFileFailed(place: .library), .none)
        XCTAssertEqual(notOwed.phase, .notOwed)

        var owed = Order(drawerOwed: true)
        XCTAssertEqual(owed.friendFileFailed(place: .library), .none, "no file arrived, so nothing was held back")
        XCTAssertEqual(owed.phase, .owed)
    }

    func testAFailureAfterTheFriendsItemOpenedChangesNothing() {
        var order = Order(drawerOwed: true)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .none)
        order.friendItemOpened()
        XCTAssertEqual(order.moved(to: .item), .none)
        XCTAssertEqual(order.phase, .waitingForLibrary)

        XCTAssertEqual(order.friendFileFailed(place: .item), .none)

        XCTAssertEqual(order.phase, .waitingForLibrary, "the first file's item is the friend's, and the drawer still waits for the Library")
        XCTAssertFalse(order.playsWelcomeSampleOnClose)
    }

    /// #4834 finding 2: an item the listener opened themselves while a friend's link waited is not the friend's item,
    /// so that link failing still brings the drawer back and lets Done play the Welcome sample.
    func testAFailureAfterAnItemTheListenerOpenedThemselvesBringsTheDrawerBack() {
        var order = Order(drawerOwed: true)
        XCTAssertEqual(order.settle(at: .library), .presentDrawer)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .withdrawDrawer)
        XCTAssertEqual(order.moved(to: .item), .none, "the listener opened this item; no import said it was the friend's")

        XCTAssertEqual(order.moved(to: .elsewhere), .none, "the failure sheet")
        XCTAssertEqual(order.friendFileFailed(place: .elsewhere), .none)
        XCTAssertEqual(order.moved(to: .item), .none)
        XCTAssertEqual(order.moved(to: .library), .presentDrawer)
        XCTAssertTrue(order.playsWelcomeSampleOnClose)
    }

    /// Neighbouring sequences for the same predicate: only the import's own signal makes an item the friend's.
    func testWhichItemVisitsCountAsTheFriendsWhenALinkFails() {
        enum Event { case item, elsewhere, library, friendItemOpened }
        // (name, events, drawer shown before any failure, held back after the failure)
        let rows: [(String, [Event], Bool, Bool)] = [
            ("own item then failure sheet", [.item, .elsewhere], false, false),
            ("own item then back to library", [.item, .library], false, false),
            ("own item, library, own item again", [.item, .library, .item, .library], false, false),
            ("review sheet then the friend's item", [.elsewhere, .friendItemOpened, .item], false, true),
            ("a friend import with no review sheet", [.friendItemOpened, .item], false, true),
            ("friend's item then back to library", [.friendItemOpened, .item, .library], true, true),
            ("a friend import that opened its item before the place changed", [.friendItemOpened], false, true),
            ("own item, then the friend's import", [.item, .friendItemOpened], false, true),
            ("own item, review, then the friend's item", [.item, .elsewhere, .friendItemOpened, .item], false, true),
            ("review sheet only", [.elsewhere], false, false),
            ("no movement", [], false, false),
        ]
        for (name, events, drawerShownBeforeFailure, heldBackAfterFailure) in rows {
            var order = Order(drawerOwed: true)
            XCTAssertEqual(order.settle(at: .library), .presentDrawer, name)
            XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .withdrawDrawer, name)
            XCTAssertEqual(order.phase, .waitingForFriendItem, name)
            var shown = false
            for event in events {
                let action: Order.Action
                switch event {
                case .item: action = order.moved(to: .item)
                case .elsewhere: action = order.moved(to: .elsewhere)
                case .library: action = order.moved(to: .library)
                case .friendItemOpened: order.friendItemOpened(); action = .none
                }
                if action == .presentDrawer { shown = true }
            }
            XCTAssertEqual(shown, drawerShownBeforeFailure, "\(name): drawer before any failure")
            _ = order.friendFileFailed(place: .elsewhere)
            if !shown {
                XCTAssertEqual(order.phase == .owed, !heldBackAfterFailure, "\(name): the failure owes the drawer unless the friend item opened")
                XCTAssertEqual(!order.playsWelcomeSampleOnClose, heldBackAfterFailure, "\(name): held back")
            }
        }
    }

    func testAFriendItemOpeningWithNoFileWaitingChangesNothing() {
        var notOwed = Order(drawerOwed: false)
        notOwed.friendItemOpened()
        XCTAssertEqual(notOwed.phase, .notOwed)
        var showing = Order(drawerOwed: true)
        _ = showing.settle(at: .library)
        showing.friendItemOpened()
        XCTAssertEqual(showing.phase, .drawerShowing)
    }

    /// #4672 PR 3: the Follow card needs to know a friend's item opened in this launch, from the import's own signal.
    func testReachedFriendItemComesFromTheImportsSignalAndNotFromTheListenersPlace() {
        enum Event { case arrived, item, elsewhere, library, friendItemOpened }
        let rows: [(String, Bool, [Event], Bool)] = [
            ("no file", true, [], false),
            ("file arrived, nothing opened", true, [.arrived], false),
            ("own item while a file waits", true, [.arrived, .item], false),
            ("the friend's item opened", true, [.arrived, .friendItemOpened], true),
            ("review sheet then the friend's item", true, [.arrived, .elsewhere, .friendItemOpened, .item], true),
            ("own item, then the friend's import", true, [.arrived, .item, .friendItemOpened], true),
            ("import signal with no file waiting", true, [.friendItemOpened], false),
            ("returning launch (drawer not owed)", false, [.arrived, .friendItemOpened], false),
        ]
        for (name, owed, events, expected) in rows {
            var order = Order(drawerOwed: owed)
            XCTAssertFalse(order.reachedFriendItem, name)
            for event in events {
                switch event {
                case .arrived: _ = order.friendFileArrived(drawerHasPicks: false)
                case .item: _ = order.moved(to: .item)
                case .elsewhere: _ = order.moved(to: .elsewhere)
                case .library: _ = order.moved(to: .library)
                case .friendItemOpened: order.friendItemOpened()
                }
            }
            XCTAssertEqual(order.reachedFriendItem, expected, name)
        }
    }

    // MARK: #5602, the pick screen

    func testThePickIsSpentWhenFriendItemOpens() {
        var order = Order(drawerOwed: true, opening: .pick)
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .none)
        XCTAssertEqual(order.settle(at: .library), .none, "the friend's file comes first")
        order.friendItemOpened()
        XCTAssertTrue(order.reachedFriendItem)
        XCTAssertEqual(order.phase, .notOwed)
        XCTAssertEqual(order.moved(to: .library), .none, "the pick doesn't come back on the next Library visit, as the drawer did")
        XCTAssertEqual(order.carry, .nothing)
    }

    func testPickReturnsAfterFriendFileFails() {
        var order = Order(drawerOwed: true, opening: .pick)
        XCTAssertEqual(order.settle(at: .library), .presentDrawer, "the pick shows once the launch settles")
        XCTAssertEqual(order.friendFileArrived(drawerHasPicks: false), .withdrawDrawer, "an untouched pick makes way")
        XCTAssertEqual(order.friendFileFailed(place: .library), .presentDrawer, "and comes back when the file fails")
    }

    func testTheDrawerOpeningStillWaitsForTheLibraryAfterTheFriendItem() {
        var order = Order(drawerOwed: true)
        XCTAssertEqual(order.opening, .drawer)
        _ = order.friendFileArrived(drawerHasPicks: false)
        _ = order.settle(at: .library)
        order.friendItemOpened()
        XCTAssertEqual(order.phase, .waitingForLibrary)
    }
}
