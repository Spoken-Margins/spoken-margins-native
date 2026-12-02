import XCTest
@testable import SessionKit
@testable import SpokenMarginsApp

/// #5602: with the guided start, a fresh install opens on the pick screen instead of the drawer; the podcast tile opens the
/// drawer guided, whose Listen follows a show and plays it, or says it has nothing to play and undoes the follow.
@MainActor
final class FirstRunGuideDrawerTests: XCTestCase {
    private var followed: [String] = []
    private var unfollowed: [String] = []

    private func freshDefaults() throws -> UserDefaults {
        let name = "FirstRunGuideDrawerTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    private func makeDrawer(defaults: UserDefaults, guide: FirstRunGuideModel, plays: Bool) throws -> CatalogDrawerModel {
        let bundled = try XCTUnwrap(Bundle.main.url(forResource: "catalog", withExtension: "json"))
        let cache = FileManager.default.temporaryDirectory.appending(path: "first-run-guide-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        let store = SourceCatalogStore(bundledCatalogURL: bundled, cacheDirectory: cache) { _, _ in
            throw URLError(.notConnectedToInternet)
        }
        return CatalogDrawerModel(
            store: store,
            defaults: defaults,
            subscriptions: { [] },
            follow: { [unowned self] feedURL in
                self.followed.append(feedURL)
                return "source-\(self.followed.count)"
            },
            packetOpenFailures: PacketOpenFailurePresenter(),
            packs: CatalogDrawerPackActions(
                followQuietly: { _ in "quiet" },
                refreshAfterBatch: {},
                notForMe: { .empty },
                currentNotForMe: { .empty },
                hiddenSources: { [] },
                hide: { _, _ in },
                showAgain: { _ in },
                unfollow: { [unowned self] feedURL, _ in self.unfollowed.append(feedURL); return true }
            ),
            guide: guide,
            guidedListen: { _ in plays }
        )
    }

    private func pollUntil(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(10)
        while !condition() && Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    /// A model whose store opened empty, as a fresh install's does before the Welcome sample is seeded.
    private func newListenersModel() -> Gate1AppModel {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.libraryWasEmptyAtLaunch = true
        return model
    }

    func testALibraryThatWasNotEmptyAtLaunchNeverGetsThePick() throws {
        // Also what a Library that could not be opened looks like: the flag stays false (the review on #5602).
        let defaults = try freshDefaults()
        let guide = FirstRunGuideModel(defaults: defaults)
        let drawer = try makeDrawer(defaults: defaults, guide: guide, plays: true)
        drawer.noteLaunch(of: Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient()))
        drawer.settleFirstRun(at: .library)
        XCTAssertFalse(guide.showsPick)
        XCTAssertFalse(drawer.isPresented)
    }

    func testAFriendsFileAfterSkipIsNoFirstLaunchArrival() throws {
        let defaults = try freshDefaults()
        let guide = FirstRunGuideModel(defaults: defaults)
        let drawer = try makeDrawer(defaults: defaults, guide: guide, plays: true)
        drawer.noteLaunch(of: newListenersModel())
        drawer.settleFirstRun(at: .library)
        guide.skip()
        drawer.friendFileArrived()
        drawer.friendItemOpened("friend-item")
        XCTAssertNil(FirstLaunchArrival(defaults: defaults).itemId, "the listener already chose; no follow card is owed")
        XCTAssertFalse(defaults.bool(forKey: CatalogDrawerModel.owedAfterFriendFileFailedKey))
    }

    func testAFreshInstallOwesThePickNotTheDrawer() throws {
        let defaults = try freshDefaults()
        let guide = FirstRunGuideModel(defaults: defaults)
        let drawer = try makeDrawer(defaults: defaults, guide: guide, plays: true)
        drawer.noteLaunch(of: newListenersModel())
        drawer.settleFirstRun(at: .library)
        XCTAssertTrue(guide.showsPick)
        XCTAssertFalse(drawer.isPresented, "the drawer no longer opens on launch")
        XCTAssertEqual(guide.guide.number, 1)
        guide.skip()
        XCTAssertTrue(guide.pickSeen)
        XCTAssertEqual(guide.guide.step, .done)
    }

    func testAFriendsItemSpendsThePick() throws {
        let defaults = try freshDefaults()
        let guide = FirstRunGuideModel(defaults: defaults)
        let drawer = try makeDrawer(defaults: defaults, guide: guide, plays: true)
        drawer.noteLaunch(of: newListenersModel())
        drawer.friendFileArrived()
        drawer.settleFirstRun(at: .library)
        XCTAssertFalse(guide.showsPick, "a friend's file comes first")
        drawer.friendItemOpened("friend-item")
        XCTAssertTrue(guide.pickSeen)
        drawer.listenerMoved(to: .library)
        XCTAssertFalse(guide.showsPick, "the pick doesn't come back once the friend's item opened")
    }

    func testGuidedListenPlaysAndClosesWithoutMarkingTheDrawerSeen() async throws {
        let defaults = try freshDefaults()
        let guide = FirstRunGuideModel(defaults: defaults)
        let drawer = try makeDrawer(defaults: defaults, guide: guide, plays: true)
        await drawer.load()
        drawer.presentGuided()
        XCTAssertTrue(drawer.isGuided)
        XCTAssertFalse(drawer.showsPacksChip)
        let entry = try XCTUnwrap(drawer.entries.first)
        drawer.listen(to: entry)
        await pollUntil { !drawer.isPresented }
        drawer.didDismiss()
        XCTAssertEqual(followed, [entry.feedURL])
        XCTAssertFalse(defaults.bool(forKey: CatalogDrawerModel.seenKey), "the guided drawer is the pick's, not the first-run drawer")
    }

    func testAShowWithNothingToPlaySaysSoAndIsUnfollowed() async throws {
        let defaults = try freshDefaults()
        let guide = FirstRunGuideModel(defaults: defaults)
        let drawer = try makeDrawer(defaults: defaults, guide: guide, plays: false)
        await drawer.load()
        drawer.presentGuided()
        let entry = try XCTUnwrap(drawer.entries.first)
        drawer.listen(to: entry)
        await pollUntil { drawer.guidedListens[entry.id] == .noEpisodes }
        XCTAssertTrue(drawer.isPresented, "the drawer stays")
        XCTAssertEqual(unfollowed, [entry.feedURL])
        XCTAssertNil(drawer.followStates[entry.id])
    }
}
