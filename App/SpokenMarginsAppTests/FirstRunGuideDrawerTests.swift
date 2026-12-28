import SessionKit
import XCTest
@testable import SessionKit
@testable import SpokenMarginsApp

/// #5602: with the guided start, a fresh install opens on the pick screen instead of the drawer; the podcast tile opens the
/// drawer guided. #6005: its Listen plays a show's newest episode and follows nothing, or says it has nothing to play;
/// its + follows and plays nothing.
@MainActor
final class FirstRunGuideDrawerTests: XCTestCase {
    private var followed: [String] = []
    private var unfollowed: [String] = []
    /// Feeds whose newest episode an unfollowed Listen added, and the items started once the drawer closed.
    private var addedNewest: [String] = []
    private var played: [String] = []
    /// Source ids a Listen played through the followed path.
    private var followedListens: [String] = []
    private var subscriptions: [FeedSubscription] = []

    private func freshDefaults() throws -> UserDefaults {
        let name = "FirstRunGuideDrawerTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    private func makeDrawer(
        defaults: UserDefaults, guide: FirstRunGuideModel, plays: Bool, newestEpisode: String? = "episode-item"
    ) throws -> CatalogDrawerModel {
        let bundled = try XCTUnwrap(Bundle.main.url(forResource: "catalog", withExtension: "json"))
        let cache = FileManager.default.temporaryDirectory.appending(path: "first-run-guide-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        let store = SourceCatalogStore(bundledCatalogURL: bundled, cacheDirectory: cache) { _, _ in
            throw URLError(.notConnectedToInternet)
        }
        return CatalogDrawerModel(
            store: store,
            defaults: defaults,
            subscriptions: { [unowned self] in self.subscriptions },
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
            episodes: CatalogDrawerEpisodeActions(
                add: { _ in .failed("unused") },
                play: { [unowned self] itemId in self.played.append(itemId) },
                reportAdded: { _, _ in }
            ),
            guide: guide,
            guidedListen: { [unowned self] sourceId in self.followedListens.append(sourceId); return plays },
            taste: CatalogDrawerTasteActions(
                addNewestEpisode: { [unowned self] feedURL, _ in self.addedNewest.append(feedURL); return newestEpisode },
                addTaster: { _ in "taster-item" },
                playTaster: { [unowned self] itemId, _ in self.played.append(itemId) },
                isOffline: { false },
                libraryHasOwnItems: { false }
            )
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

    func testAFriendsItemHoldsThePickUntilItsMarginsAreHeard() throws {
        let defaults = try freshDefaults()
        let guide = FirstRunGuideModel(defaults: defaults)
        let drawer = try makeDrawer(defaults: defaults, guide: guide, plays: true)
        drawer.noteLaunch(of: newListenersModel())
        drawer.friendFileArrived()
        drawer.settleFirstRun(at: .library)
        XCTAssertFalse(guide.showsPick, "a friend's file comes first")
        drawer.friendItemOpened("friend-item")
        // #6008: the four stay owed for when the friend has heard what they were sent.
        XCTAssertFalse(guide.pickSeen)
        XCTAssertTrue(FirstRunPathStore(defaults: defaults).picturesOwed)
        XCTAssertEqual(FirstRunPathStore(defaults: defaults).friendItemId, "friend-item")
        drawer.listenerMoved(to: .library)
        XCTAssertFalse(guide.showsPick, "the pick doesn't come back once the friend's item opened")

        // Nor does the next launch open it: it waits for the friend's Margins.
        let next = FirstRunGuideModel(defaults: defaults)
        let relaunched = try makeDrawer(defaults: defaults, guide: next, plays: true)
        relaunched.noteLaunch(of: newListenersModel())
        relaunched.settleFirstRun(at: .library)
        XCTAssertFalse(next.showsPick)
    }

    func testListenPlaysTheNewestEpisodeFollowsNothingAndClosesWithoutMarkingTheDrawerSeen() async throws {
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
        XCTAssertEqual(played, [], "it starts once the sheet has closed, as a search episode does")
        drawer.didDismiss()
        XCTAssertEqual(addedNewest, [entry.feedURL])
        XCTAssertEqual(played, ["episode-item"])
        XCTAssertEqual(followed, [], "Listen follows nothing")
        XCTAssertEqual(followedListens, [], "an unfollowed show doesn't go through the followed path")
        XCTAssertFalse(defaults.bool(forKey: CatalogDrawerModel.seenKey), "the guided drawer is the pick's, not the first-run drawer")
    }

    func testAShowWithNothingToPlaySaysSoAndFollowsNothing() async throws {
        let defaults = try freshDefaults()
        let guide = FirstRunGuideModel(defaults: defaults)
        let drawer = try makeDrawer(defaults: defaults, guide: guide, plays: false, newestEpisode: nil)
        await drawer.load()
        drawer.presentGuided()
        let entry = try XCTUnwrap(drawer.entries.first)
        drawer.listen(to: entry)
        await pollUntil { drawer.guidedListens[entry.id] == .noEpisodes }
        XCTAssertTrue(drawer.isPresented, "the drawer stays")
        XCTAssertEqual(followed, [])
        XCTAssertEqual(unfollowed, [], "nothing was followed, so nothing is undone")
        XCTAssertNil(drawer.followStates[entry.id])
    }

    func testThePlusFollowsWithoutPlayingAndTheDrawerStays() async throws {
        let defaults = try freshDefaults()
        let guide = FirstRunGuideModel(defaults: defaults)
        let drawer = try makeDrawer(defaults: defaults, guide: guide, plays: true)
        await drawer.load()
        drawer.presentGuided()
        let entry = try XCTUnwrap(drawer.entries.first)
        drawer.toggleRowFollow(entry)
        await pollUntil { drawer.followStates[entry.id] == .followed }
        XCTAssertEqual(followed, [entry.feedURL])
        XCTAssertTrue(drawer.isPresented, "+ plays nothing, so the drawer stays")
        XCTAssertEqual(addedNewest, [])
        XCTAssertEqual(followedListens, [])
        XCTAssertEqual(played, [])
    }

    func testListenOnAShowAlreadyFollowedPlaysThroughTheFollowedPath() async throws {
        let defaults = try freshDefaults()
        let guide = FirstRunGuideModel(defaults: defaults)
        let drawer = try makeDrawer(defaults: defaults, guide: guide, plays: true)
        await drawer.load()
        drawer.presentGuided()
        let entry = try XCTUnwrap(drawer.entries.first)
        subscriptions = [FeedSubscription(id: "subscription-known", source: SourceIdentity(
            id: "source-known", kind: .podcastFeed, canonicalURL: entry.feedURL, host: "feeds.example", title: entry.title))]
        drawer.listen(to: entry)
        await pollUntil { !drawer.isPresented }
        drawer.didDismiss()
        XCTAssertEqual(followedListens, ["source-known"])
        XCTAssertEqual(addedNewest, [], "no unfollowed copy of a followed show's episode")
        XCTAssertEqual(followed, [])
    }
}
