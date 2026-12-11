import XCTest
@testable import SessionKit

final class AppNavigationStateTests: XCTestCase {
    func testEachRootRetainsAnIndependentNavigationPath() {
        var navigation = AppNavigationState()

        navigation.push(.item("library-item"), recordingIsLocked: false)
        navigation.select(.sources, recordingIsLocked: false)
        navigation.push(.item("source-item"), recordingIsLocked: false)
        navigation.select(.margins, recordingIsLocked: false)
        navigation.push(.marginDetail("margin-1"), recordingIsLocked: false)

        XCTAssertEqual(navigation.selectedRoot, .margins)
        XCTAssertEqual(navigation.paths[.library], [.item("library-item")])
        XCTAssertEqual(navigation.paths[.sources], [.item("source-item")])
        XCTAssertEqual(navigation.paths[.margins], [.marginDetail("margin-1")])
    }

    /// #3214: the Item screen's back button names the tab it lands on, for each tab an item opens from.
    func testItemBackButtonNamesTheTabTheListenerLeft() {
        var navigation = AppNavigationState()
        XCTAssertEqual(navigation.selectedRoot.itemBackTitle, "Library")
        navigation.select(.sources, recordingIsLocked: false)
        XCTAssertEqual(navigation.selectedRoot.itemBackTitle, "Following")
        navigation.select(.margins, recordingIsLocked: false)
        XCTAssertEqual(navigation.selectedRoot.itemBackTitle, "Margins")
        navigation.select(.settings, recordingIsLocked: false)
        XCTAssertEqual(navigation.selectedRoot.itemBackTitle, "Back")
    }

    /// #1784: the add sheet's "Search podcasts by name" closes the sheet and asks for the catalog once.
    func testSearchingPodcastsFromTheAddSheetClosesItAndAsksForTheCatalogOnce() {
        var navigation = AppNavigationState()
        navigation.addSourceRoute = .linkOrPodcast

        navigation.searchPodcastsFromAddSheet()

        XCTAssertNil(navigation.addSourceRoute)
        XCTAssertTrue(navigation.takeCatalogRequest())
        XCTAssertFalse(navigation.takeCatalogRequest(), "a later dismissal must not reopen the catalog")
    }

    func testClosingTheAddSheetWithoutSearchingNeverOpensTheCatalog() {
        var navigation = AppNavigationState()
        navigation.addSourceRoute = .linkOrPodcast
        navigation.addSourceRoute = nil
        XCTAssertFalse(navigation.takeCatalogRequest())
    }

    /// #479: the root view holds Following's place across the screen switches that destroy its list.
    func testFollowingKeepsItsPlaceWhileOtherRootsAreUsed() {
        var navigation = AppNavigationState()
        XCTAssertEqual(navigation.followingScroll, FollowingScrollMemory())

        navigation.followingScroll = FollowingScrollMemory(topEntryId: "b", order: ["a", "b", "c"])
        navigation.select(.sources, recordingIsLocked: false)
        navigation.select(.library, recordingIsLocked: false)
        navigation.push(.item("library-item"), recordingIsLocked: false)

        XCTAssertEqual(navigation.followingScroll.restoreTarget(in: ["a", "c"]), "c")
    }

    /// #2395: the Library list keeps its place across opening an item, apart from Following's.
    func testLibraryKeepsItsPlaceAcrossOpeningAnItem() {
        var navigation = AppNavigationState()
        XCTAssertEqual(navigation.libraryScroll, FollowingScrollMemory())

        navigation.libraryScroll = FollowingScrollMemory(topEntryId: "c", order: ["a", "b", "c", "d"])
        navigation.push(.item("c"), recordingIsLocked: false)
        navigation.select(.sources, recordingIsLocked: false)
        navigation.select(.library, recordingIsLocked: false)

        XCTAssertEqual(navigation.libraryScroll.restoreTarget(in: ["a", "b", "c", "d", "e"]), "c")
        XCTAssertEqual(navigation.libraryScroll.restoreTarget(in: ["a", "b", "d"]), "d", "the item just finished or deleted: the next row down")
        XCTAssertNil(navigation.libraryScroll.restoreTarget(in: []))
        XCTAssertEqual(navigation.followingScroll, FollowingScrollMemory(), "Following's place is its own")
    }

    /// #1254: Settings is the fourth root, one tap from Library, with a path of its own.
    func testSettingsIsTheFourthRootWithItsOwnPath() {
        XCTAssertEqual(AppRoot.allCases.map(\.title), ["Library", "Following", "Margins", "Settings"])
        var navigation = AppNavigationState()
        navigation.select(.settings, recordingIsLocked: false)

        XCTAssertEqual(navigation.selectedRoot, .settings)
        XCTAssertEqual(navigation.paths[.settings], [])
    }

    func testExplicitRootPushDoesNotChangeTheSelectedRoot() {
        var navigation = AppNavigationState()
        navigation.select(.sources, recordingIsLocked: false)

        navigation.push(.settings, in: .library, recordingIsLocked: false)

        XCTAssertEqual(navigation.selectedRoot, .sources)
        XCTAssertEqual(navigation.paths[.library], [.settings])
        XCTAssertEqual(navigation.paths[.sources], [])
    }

    func testRecordingLockRejectsRootPathAndTaskMutations() {
        var navigation = AppNavigationState()
        navigation.push(.item("current-item"), recordingIsLocked: false)
        navigation.present(.nowPlaying, recordingIsLocked: false)
        let lockedState = navigation

        navigation.select(.sources, recordingIsLocked: true)
        navigation.push(.item("other-item"), recordingIsLocked: true)
        navigation.push(.marginDetail("other-margin"), in: .margins, recordingIsLocked: true)
        navigation.present(.settings, recordingIsLocked: true)
        navigation.dismissTask(recordingIsLocked: true)

        XCTAssertEqual(navigation, lockedState)
    }

    func testTaskCanBeDismissedAfterRecordingUnlocks() {
        var navigation = AppNavigationState()
        navigation.present(.nowPlaying, recordingIsLocked: false)

        navigation.dismissTask(recordingIsLocked: false)

        XCTAssertNil(navigation.taskRoute)
    }

    /// The place drops a tapped item still being read (#2505): scrolling keeps the tap, moving anywhere drops it.
    func testThePlaceIgnoresScrollingAndChangesWithEveryMove() {
        var navigation = AppNavigationState()
        let start = navigation.place
        navigation.libraryScroll = FollowingScrollMemory(topEntryId: "c", order: ["a", "b", "c"])
        navigation.followingScroll = FollowingScrollMemory(topEntryId: "x", order: ["x"])
        XCTAssertEqual(navigation.place, start, "scrolling a list is not leaving it")

        var moved = navigation
        moved.select(.settings, recordingIsLocked: false)
        XCTAssertNotEqual(moved.place, start, "another tab")
        moved = navigation
        moved.push(.item("c"), recordingIsLocked: false)
        XCTAssertNotEqual(moved.place, start, "a pushed screen")
        moved = navigation
        moved.present(.nowPlaying, recordingIsLocked: false)
        XCTAssertNotEqual(moved.place, start, "a task")
        moved = navigation
        moved.addSourceRoute = .linkOrPodcast
        XCTAssertNotEqual(moved.place, start, "the add sheet")
    }

    /// #5473: the open collection is navigation state, so it outlives the tabs an item open destroys, and Back from it
    /// leaves the tab paths alone. Opening it is a change of place, which drops a tapped item still being read (#2505).
    func testTheOpenCollectionSurvivesOpeningAnItemAndBackClearsOnlyIt() {
        var navigation = AppNavigationState()
        navigation.push(.item("library-item"), recordingIsLocked: false)
        let before = navigation.place
        navigation.libraryCollection = "daily-brief"
        XCTAssertNotEqual(navigation.place, before, "opening a collection is a new place")

        navigation.select(.sources, recordingIsLocked: false)
        navigation.select(.library, recordingIsLocked: false)
        XCTAssertEqual(navigation.libraryCollection, "daily-brief", "switching tabs keeps it, like a tab's path")

        navigation.libraryCollection = nil
        XCTAssertEqual(navigation.paths[.library], [.item("library-item")], "Back from the collection leaves the paths")
        XCTAssertEqual(navigation.place, before)
    }

    /// #5619: tapping the Library tab while a collection's screen is open goes back to the Library itself, on the
    /// first tap, and leaves the other tabs alone.
    func testTappingTheSelectedLibraryTabClosesTheOpenCollection() {
        var navigation = AppNavigationState()
        navigation.push(.item("source-item"), in: .sources, recordingIsLocked: false)
        navigation.libraryScroll = FollowingScrollMemory(topEntryId: "b", order: ["a", "b"])
        navigation.libraryCollection = "collection-ai"

        navigation.tapTab(.library, recordingIsLocked: false)

        XCTAssertNil(navigation.libraryCollection, "one tap on the selected tab closes the collection")
        XCTAssertEqual(navigation.selectedRoot, .library)
        XCTAssertEqual(navigation.paths[.sources], [.item("source-item")], "other tabs keep their screens")
        XCTAssertEqual(navigation.libraryScroll, FollowingScrollMemory(topEntryId: "b", order: ["a", "b"]))

        let atRoot = navigation
        navigation.tapTab(.library, recordingIsLocked: false)
        XCTAssertEqual(navigation, atRoot, "a tap at the Library root changes nothing")
    }

    /// Switching tabs keeps the open collection, so coming back to the Library shows it again; only a tap on the tab
    /// already showing closes it.
    func testSwitchingTabsKeepsTheOpenCollection() {
        var navigation = AppNavigationState()
        navigation.libraryCollection = "collection-ai"

        navigation.tapTab(.margins, recordingIsLocked: false)
        XCTAssertEqual(navigation.selectedRoot, .margins)
        XCTAssertEqual(navigation.libraryCollection, "collection-ai")

        navigation.tapTab(.library, recordingIsLocked: false)
        XCTAssertEqual(navigation.selectedRoot, .library)
        XCTAssertEqual(navigation.libraryCollection, "collection-ai", "arriving on the Library is not a re-tap")
    }

    /// A root chosen by code (a link, a request from the model) never closes the collection, and a locked recording
    /// keeps the tab tap from doing anything.
    func testOnlyAnUnlockedTabTapClosesTheCollection() {
        var navigation = AppNavigationState()
        navigation.libraryCollection = "collection-ai"

        navigation.select(.library, recordingIsLocked: false)
        XCTAssertEqual(navigation.libraryCollection, "collection-ai")

        navigation.tapTab(.library, recordingIsLocked: true)
        XCTAssertEqual(navigation.libraryCollection, "collection-ai")
    }
}
