import XCTest
@testable import SessionKit
import SessionKitFeeds
import SessionKitPersistence
@testable import SpokenMarginsApp

/// B1 M1: a fresh install opens the podcast drawer once; it works offline from the bundled
/// snapshot; one tap follows and the row shows it.
@MainActor
final class CatalogDrawerTests: XCTestCase {
    private final class FollowLog {
        var feeds: [String] = []
        var subscriptions: [FeedSubscription] = []
        /// Feeds that settle on another URL once followed.
        var moves: [String: String] = [:]
        var failing = false
        var subscriptionReads = 0
    }

    private func makeDrawer(
        defaults: UserDefaults, log: FollowLog, searcher: PodcastNameSearch? = nil,
        startFirstListen: (@MainActor ([String], Bool) async -> Void)? = nil,
        libraryHoldsFriendPacket: (@Sendable () async -> Bool)? = nil,
        openFriendLink: (@MainActor (URL) -> Void)? = nil,
        episodes: CatalogDrawerEpisodeActions? = nil
    ) throws -> CatalogDrawerModel {
        let bundled = try XCTUnwrap(Bundle.main.url(forResource: "catalog", withExtension: "json"), "catalog snapshot is bundled")
        let cache = FileManager.default.temporaryDirectory.appending(path: "catalog-drawer-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        // Offline: every remote fetch fails, so the drawer must run from the bundled snapshot.
        let store = SourceCatalogStore(bundledCatalogURL: bundled, cacheDirectory: cache) { _, _ in
            throw URLError(.notConnectedToInternet)
        }
        return CatalogDrawerModel(
            store: store,
            defaults: defaults,
            subscriptions: {
                log.subscriptionReads += 1
                return log.subscriptions
            },
            follow: { feedURL in
                if log.failing { throw URLError(.timedOut) }
                log.feeds.append(feedURL)
                let sourceId = "source-\(log.feeds.count)"
                let settled = log.moves[feedURL] ?? feedURL
                log.subscriptions.append(FeedSubscription(
                    id: "subscription-\(log.feeds.count)",
                    source: SourceIdentity(id: sourceId, kind: .podcastFeed, canonicalURL: settled, host: URL(string: settled)?.host ?? "")
                ))
                return sourceId
            },
            searcher: searcher,
            startFirstListen: startFirstListen,
            libraryHoldsFriendPacket: libraryHoldsFriendPacket,
            openFriendLink: openFriendLink,
            packetOpenFailures: PacketOpenFailurePresenter(),
            episodes: episodes
        )
    }

    private func freshDefaults() throws -> UserDefaults {
        let name = "CatalogDrawerTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    /// #2851: Done on the first-run opening plays the first pick, by tap order, once its follow has landed.
    func testDoneOnTheFirstRunOpeningStartsTheFirstListenWithPicksInTapOrder() async throws {
        let log = FollowLog()
        var started: [[String]] = []
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: log) { ids, _ in started.append(ids) }
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        await drawer.load()
        let picks = Array(drawer.entries.prefix(2))
        drawer.toggleFollow(picks[1])
        drawer.toggleFollow(picks[0])

        drawer.finish()
        XCTAssertFalse(drawer.isPresented)
        await drawer.playFirstListenIfRequested()

        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.count, 2)
        // #4285: Done waits for the first pick that lands, then the rest that landed, in tap order. Here both did.
        XCTAssertEqual(started.first, ["source-1", "source-2"], "the first tapped leads, the other follows in tap order")
        XCTAssertEqual(log.feeds, [picks[1].feedURL, picks[0].feedURL])

        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started.count, 1, "plays once")
    }

    /// #4290: Done on the preview a Shortcut opened closes the whole drawer and plays nothing, on the first-run opening
    /// too (bringing shows in from Apple Podcasts is not a first pick). Cancel only pops back to the drawer's list.
    func testDoneAfterAShortcutImportClosesTheDrawerAndPlaysNothing() async throws {
        var started: [[String]] = []
        let defaults = try freshDefaults()
        let drawer = CatalogDrawerModel(
            store: nil, defaults: defaults, subscriptions: { [] }, follow: { _ in "" },
            makeOPMLImport: { OPMLImportModel(subscriptions: { [] }, follow: { _ in }, didFollow: {}) },
            startFirstListen: { ids, _ in started.append(ids) }
        )
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        XCTAssertTrue(drawer.isPresented)

        // Cancel on the preview: the list closes, the drawer stays.
        XCTAssertTrue(drawer.openShortcutImport(feedLinks: ["Pod One https://feeds.example.com/pod1.xml"]))
        drawer.shortcutImport = nil
        XCTAssertTrue(drawer.isPresented)

        XCTAssertTrue(drawer.openShortcutImport(feedLinks: ["Pod One https://feeds.example.com/pod1.xml"]))
        XCTAssertEqual(drawer.shortcutImport?.origin, .shortcut)
        drawer.finishAfterShortcutImport()
        XCTAssertFalse(drawer.isPresented, "Done closes the whole drawer")
        drawer.didDismiss()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started, [], "nothing plays: a Shortcut import is not a pick")
        XCTAssertNil(drawer.shortcutImport)
        XCTAssertTrue(defaults.bool(forKey: CatalogDrawerModel.seenKey), "the first-run opening is spent")
    }

    #if !SPOKEN_MARGINS_LEGACY
    /// #4290: the action's no-links error speaks to a listener who added our Shortcut, in the words the guide's tests pin.
    func testTheShortcutsNoLinksErrorIsTheGuidesWording() {
        XCTAssertEqual(FollowPodcastsShortcutError.noLinks.errorDescription, ApplePodcastsImportShortcut.noLinksMessage)
    }
    #endif

    func testDoneWithNothingFollowedStartsTheFirstListenWithNoPicksSoTheWelcomeSamplePlays() async throws {
        var started: [[String]] = []
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog()) { ids, _ in started.append(ids) }
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.finish()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started, [[]])
    }

    func testAFailedFollowIsNotAPickAndASwipeOrAFollowingOpeningDoesNotPlay() async throws {
        let log = FollowLog()
        var started: [[String]] = []
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: log) { ids, _ in started.append(ids) }
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        await drawer.load()
        log.failing = true
        drawer.toggleFollow(try XCTUnwrap(drawer.entries.first))
        drawer.finish()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started, [[]], "the failed follow is dropped from the picks")

        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.isPresented = false // swiped away
        await drawer.playFirstListenIfRequested()
        drawer.present() // from Following
        drawer.finish()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started.count, 1)
    }

    func testFreshInstallOpensOnceOfflineAndFollowsFiveInFiveTaps() async throws {
        let defaults = try freshDefaults()
        let log = FollowLog()
        let drawer = try makeDrawer(defaults: defaults, log: log)

        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        XCTAssertTrue(drawer.isPresented)
        await drawer.load()
        XCTAssertGreaterThanOrEqual(drawer.entries.count, 100)
        XCTAssertGreaterThanOrEqual(drawer.subjects.count, 8)

        let picks = Array(drawer.entries.prefix(5))
        for entry in picks { drawer.toggleFollow(entry) } // one tap each
        try await pollUntil { drawer.followedCount >= 5 }
        XCTAssertEqual(drawer.followedCount, 5)
        XCTAssertEqual(log.feeds, picks.map(\.feedURL))
        XCTAssertTrue(picks.allSatisfy { drawer.state(for: $0) == .followed })

        drawer.toggleFollow(picks[0])
        XCTAssertEqual(log.feeds.count, 5, "tapping a followed show doesn't follow it twice")

        drawer.markSeen()
        let again = try makeDrawer(defaults: defaults, log: log)
        again.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        XCTAssertFalse(again.isPresented, "opens by itself only once")
    }

    /// #224 lane FAIL: after a relaunch, one of five followed shows (its feed had moved) showed
    /// "Follow" again. The drawer keeps the followed source's id, not only the feed URL.
    func testRelaunchStillShowsAShowWhoseFeedMovedAsFollowed() async throws {
        let defaults = try freshDefaults()
        let log = FollowLog()
        let drawer = try makeDrawer(defaults: defaults, log: log)
        await drawer.load()
        let entry = try XCTUnwrap(drawer.entries.first)
        log.moves[entry.feedURL] = "https://feeds.example.net/moved/feed.xml"
        drawer.toggleFollow(entry)
        try await pollUntil { drawer.followedCount >= 1 }
        XCTAssertEqual(drawer.state(for: entry), .followed)

        let relaunched = try makeDrawer(defaults: defaults, log: log)
        await relaunched.load()
        XCTAssertEqual(relaunched.state(for: entry), .followed, "still followed after a relaunch")
        log.subscriptions.removeAll()
        XCTAssertNil(relaunched.state(for: entry), "unfollowed in Following: shows Follow again")
    }

    /// #646: follow a show, unfollow it in Following, and open the drawer again in the same app
    /// run. The one long-lived drawer still said Following and ignored a tap, because its
    /// remembered success outranked the live subscriptions.
    func testAShowUnfollowedInFollowingCanBeFollowedAgainWithoutARelaunch() async throws {
        let log = FollowLog()
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: log)
        drawer.present()
        await drawer.load()
        let entry = try XCTUnwrap(drawer.entries.first)
        drawer.toggleFollow(entry)
        try await pollUntil { drawer.followedCount >= 1 }
        XCTAssertEqual(drawer.state(for: entry), .followed)

        drawer.isPresented = false
        drawer.markSeen()
        log.subscriptions.removeAll() // unfollowed in Following
        drawer.present()

        XCTAssertNil(drawer.state(for: entry), "shows Follow again")
        XCTAssertNil(drawer.followStates(for: drawer.entries)[entry.id])
        drawer.toggleFollow(entry)
        try await pollUntil { drawer.followedCount >= 1 }
        XCTAssertEqual(log.feeds, [entry.feedURL, entry.feedURL], "the second tap really follows it again")
        XCTAssertEqual(log.subscriptions.count, 1)
        XCTAssertEqual(drawer.state(for: entry), .followed)
    }

    /// #661 (Test Desk): following One Useful Thing from the Writers row said "Following 1 show".
    func testFooterNamesANewsletterFollowedFromWritersAsANewsletter() async throws {
        let log = FollowLog()
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: log)
        await drawer.load()
        XCTAssertNil(drawer.followedSummary, "no footer before anything is followed")
        drawer.selectedSubject = "writers"
        let newsletter = try XCTUnwrap(drawer.entries.first)
        XCTAssertEqual(newsletter.contentKind, .newsletter)
        drawer.toggleFollow(newsletter)
        try await pollUntil { drawer.followedCount >= 1 }
        XCTAssertEqual(drawer.followedSummary, "Following 1 newsletter")

        drawer.selectedSubject = nil
        let show = try XCTUnwrap(drawer.entries.first { $0.contentKind == .podcast })
        drawer.toggleFollow(show)
        try await pollUntil { drawer.followedCount >= 2 }
        XCTAssertEqual(drawer.followedSummary, "Following 1 show and 1 newsletter")
    }

    /// #246 (found on the phone): the drawer stuttered while scrolling. Every row worked out its
    /// follow state twice per render, and each time read the recorded follows from UserDefaults and
    /// every subscription again. One pass over the whole catalog now reads subscriptions once.
    func testOnePassOverTheCatalogReadsSubscriptionsOnce() async throws {
        let log = FollowLog()
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: log)
        await drawer.load()
        let entries = drawer.entries
        XCTAssertGreaterThanOrEqual(entries.count, 100)
        drawer.toggleFollow(entries[0])
        try await pollUntil { drawer.followedCount >= 1 }
        log.subscriptions.append(FeedSubscription(
            id: "subscription-elsewhere",
            source: SourceIdentity(id: "source-elsewhere", kind: .podcastFeed, canonicalURL: entries[2].feedURL, host: "example")
        ))

        log.subscriptionReads = 0
        let states = drawer.followStates(for: entries)
        XCTAssertLessThanOrEqual(log.subscriptionReads, 1, "one pass over \(entries.count) rows")
        XCTAssertEqual(states[entries[0].id], .followed, "followed from the drawer")
        XCTAssertNil(states[entries[1].id])
        XCTAssertEqual(states[entries[2].id], .followed, "followed another way")
        XCTAssertEqual(states.count, 2)
    }

    /// #470: a Writers entry follows through the same path as a podcast and is stored as an
    /// article feed, so its posts arrive in Following.
    func testFollowingAWriterCreatesAnArticleFeedSubscription() async throws {
        let repository = InMemorySessionRepository()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SubstackFeedURLProtocol.self]
        let coordinator = FollowedSourceCoordinator(repository: repository, session: URLSession(configuration: configuration), signals: .app)
        let bundled = try XCTUnwrap(Bundle.main.url(forResource: "catalog", withExtension: "json"))
        let cache = FileManager.default.temporaryDirectory.appending(path: "catalog-drawer-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        let drawer = CatalogDrawerModel(
            store: SourceCatalogStore(bundledCatalogURL: bundled, cacheDirectory: cache) { _, _ in throw URLError(.notConnectedToInternet) },
            defaults: try freshDefaults(),
            subscriptions: { (try? repository.loadFeedSubscriptions()) ?? [] },
            follow: { feedURL in
                guard let candidate = try await coordinator.discover(urlString: feedURL).first else { throw FollowedSourceError.noFeedCandidates }
                return try await coordinator.follow(candidate: candidate).source.id
            }
        )
        await drawer.load()
        XCTAssertTrue(drawer.subjects.contains { $0.id == "writers" })
        drawer.selectedSubject = "writers"
        let entry = try XCTUnwrap(drawer.entries.first)
        XCTAssertEqual(entry.contentKind, .newsletter)
        drawer.toggleFollow(entry)
        try await pollUntil { drawer.state(for: entry) == .followed }
        XCTAssertEqual(drawer.state(for: entry), .followed)

        let subscription = try XCTUnwrap(repository.loadFeedSubscriptions().first)
        XCTAssertEqual(subscription.source.kind, .articleFeed)
        XCTAssertEqual(subscription.source.canonicalURL, entry.feedURL)
        XCTAssertEqual(try repository.loadFeedEntries(subscriptionId: subscription.id).map(\.title), ["A first post"])
    }

    func testSubjectFilterAndFailedFollowStayOnTheRow() async throws {
        let log = FollowLog()
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: log)
        await drawer.load()
        let subject = try XCTUnwrap(drawer.subjects.first)
        drawer.selectedSubject = subject.id
        XCTAssertFalse(drawer.entries.isEmpty)
        XCTAssertTrue(drawer.entries.allSatisfy { $0.subjects.contains(subject.id) })

        log.failing = true
        let entry = try XCTUnwrap(drawer.entries.first)
        drawer.toggleFollow(entry)
        let pollDeadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < pollDeadline {
            if case .failed = drawer.state(for: entry) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard case .failed = drawer.state(for: entry) else { return XCTFail("failure shows on the row") }
        log.failing = false
        drawer.toggleFollow(entry) // Retry
        try await pollUntil { drawer.state(for: entry) == .followed }
        XCTAssertEqual(drawer.state(for: entry), .followed)
    }

    /// #3291: a first launch opened from a friend's file opens the friend's item first; the drawer waits for the Library.
    func testAFriendsFileOnAFirstLaunchComesBeforeTheDrawer() throws {
        let defaults = try freshDefaults()
        let drawer = try makeDrawer(defaults: defaults, log: FollowLog())
        drawer.noteLaunch(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.friendFileArrived()
        drawer.settleFirstRun(at: .library)
        XCTAssertFalse(drawer.isPresented, "the friend's item hasn't opened yet")
        drawer.packetOpenFailures?.friendItemOpened(itemId: "friend-item")
        drawer.listenerMoved(to: .item)
        XCTAssertFalse(drawer.isPresented)
        drawer.listenerMoved(to: .library)
        XCTAssertTrue(drawer.isPresented, "back on the Library after the friend's item")
        drawer.isPresented = false
        drawer.didDismiss()
        XCTAssertFalse(defaults.bool(forKey: CatalogDrawerModel.deferredByFriendFileKey))
    }

    func testAFileHandedOverBeforeTheRootViewAppearsStillComesFirst() throws {
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog())
        drawer.friendFileArrived()
        drawer.noteLaunch(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.settleFirstRun(at: .library)
        XCTAssertFalse(drawer.isPresented)
        drawer.packetOpenFailures?.friendItemOpened(itemId: "friend-item")
        drawer.listenerMoved(to: .item)
        drawer.listenerMoved(to: .library)
        XCTAssertTrue(drawer.isPresented)
    }

    func testAFriendsFileWithdrawsAnUntouchedDrawerWithoutMarkingItSeen() async throws {
        let defaults = try freshDefaults()
        var started: [[String]] = []
        let drawer = try makeDrawer(defaults: defaults, log: FollowLog()) { ids, _ in started.append(ids) }
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        XCTAssertTrue(drawer.isPresented)
        drawer.friendFileArrived()
        XCTAssertFalse(drawer.isPresented)
        drawer.didDismiss()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started, [], "the Welcome article waits too")
        XCTAssertFalse(defaults.bool(forKey: CatalogDrawerModel.seenKey))

        // The friend's item never opened in this launch: the next launch still owes the drawer, Library or not.
        let next = try makeDrawer(defaults: defaults, log: FollowLog())
        next.presentIfFirstRun(libraryWasEmptyAtLaunch: false, followedSourceCount: 0)
        XCTAssertTrue(next.isPresented)
    }

    /// #3796: back on the Library after the friend's item, Done with nothing picked plays nothing, and no Terms follow.
    func testDoneWithNothingPickedAfterAFriendsItemPlaysNothing() async throws {
        var started: [[String]] = []
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog()) { ids, _ in started.append(ids) }
        drawer.noteLaunch(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.friendFileArrived()
        drawer.settleFirstRun(at: .library)
        drawer.packetOpenFailures?.friendItemOpened(itemId: "friend-item")
        drawer.listenerMoved(to: .item)
        drawer.listenerMoved(to: .library)
        XCTAssertTrue(drawer.isPresented)
        drawer.finish()
        drawer.didDismiss()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started, [], "the Welcome sample stays in the Library for a tap")
    }

    /// #3796: a pick still plays in a held-back launch, and the Welcome sample may not stand in for it.
    func testAPickAfterAFriendsItemStillPlaysButTheWelcomeSampleMayNotStandIn() async throws {
        var started: [([String], Bool)] = []
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog()) { ids, welcome in started.append((ids, welcome)) }
        drawer.noteLaunch(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.friendFileArrived()
        drawer.settleFirstRun(at: .library)
        drawer.packetOpenFailures?.friendItemOpened(itemId: "friend-item")
        drawer.listenerMoved(to: .item)
        drawer.listenerMoved(to: .library)
        await drawer.load()
        drawer.toggleFollow(try XCTUnwrap(drawer.entries.first))
        drawer.finish()
        drawer.didDismiss()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.0, ["source-1"])
        XCTAssertEqual(started.first?.1, false)
    }

    /// #3795: the held-back drawer is owed once. A kill with it up does not bring it back on the next launch.
    func testAHeldBackDrawerIsSpentWhenItOpensSoAKillDoesNotBringItBack() throws {
        let defaults = try freshDefaults()
        let drawer = try makeDrawer(defaults: defaults, log: FollowLog())
        drawer.noteLaunch(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.friendFileArrived()
        XCTAssertTrue(defaults.bool(forKey: CatalogDrawerModel.deferredByFriendFileKey), "owed to the next launch while held back")
        drawer.settleFirstRun(at: .library)
        drawer.packetOpenFailures?.friendItemOpened(itemId: "friend-item")
        drawer.listenerMoved(to: .item)
        drawer.listenerMoved(to: .library)
        XCTAssertTrue(drawer.isPresented)
        XCTAssertFalse(defaults.bool(forKey: CatalogDrawerModel.deferredByFriendFileKey), "spent as the drawer opens")

        // The app is killed with the drawer up: no didDismiss. The next launch has the friend's item in the Library.
        let next = try makeDrawer(defaults: defaults, log: FollowLog())
        next.presentIfFirstRun(libraryWasEmptyAtLaunch: false, followedSourceCount: 0)
        XCTAssertFalse(next.isPresented)
    }

    /// #3795: a friend's file that arrives while the drawer is up still owes the drawer after that friend's item.
    func testAFriendsFileWhileTheHeldBackDrawerIsUpOwesItAgain() throws {
        let defaults = try freshDefaults()
        let drawer = try makeDrawer(defaults: defaults, log: FollowLog())
        drawer.noteLaunch(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.friendFileArrived()
        drawer.settleFirstRun(at: .library)
        drawer.packetOpenFailures?.friendItemOpened(itemId: "friend-item")
        drawer.listenerMoved(to: .item)
        drawer.listenerMoved(to: .library)
        XCTAssertTrue(drawer.isPresented)
        drawer.friendFileArrived()
        XCTAssertFalse(drawer.isPresented, "withdrawn for the second friend's file")
        XCTAssertTrue(defaults.bool(forKey: CatalogDrawerModel.deferredByFriendFileKey))
        drawer.didDismiss()
        drawer.packetOpenFailures?.friendItemOpened(itemId: "friend-item")
        drawer.listenerMoved(to: .item)
        drawer.listenerMoved(to: .library)
        XCTAssertTrue(drawer.isPresented, "back after the second friend's item")
    }

    /// #3801: a friend's link that failed on a first launch leaves no empty Library: the drawer it withdrew is back
    /// once the failure sheet closes, and Done with nothing picked plays the Welcome sample as on any first launch.
    func testAFailedFriendFileBringsTheDrawerBackOnTheLibraryAndDonePlaysTheWelcomeSample() async throws {
        let defaults = try freshDefaults()
        var started: [(ids: [String], allowsWelcome: Bool)] = []
        let drawer = try makeDrawer(defaults: defaults, log: FollowLog()) { ids, allowsWelcome in started.append((ids, allowsWelcome)) }
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.friendFileArrived()
        XCTAssertFalse(drawer.isPresented, "withdrawn for the friend's file")
        drawer.didDismiss()
        XCTAssertTrue(defaults.bool(forKey: CatalogDrawerModel.deferredByFriendFileKey))

        drawer.friendFileFailed(at: .library)

        XCTAssertTrue(drawer.isPresented, "the Library is not left empty")
        XCTAssertFalse(defaults.bool(forKey: CatalogDrawerModel.deferredByFriendFileKey), "spent as the drawer opens")
        drawer.finish()
        drawer.didDismiss()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started.map(\.allowsWelcome), [true], "no friend's item is in the Library, so the Welcome sample may play")
    }

    /// #3801: a failure that closes while the listener is elsewhere owes the drawer for the next visit to the Library.
    func testAFailedFriendFileClosedElsewhereBringsTheDrawerBackAtTheNextLibraryVisit() throws {
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog())
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.friendFileArrived()
        drawer.didDismiss()

        drawer.friendFileFailed(at: .elsewhere)
        XCTAssertFalse(drawer.isPresented)
        drawer.listenerMoved(to: .library)
        XCTAssertTrue(drawer.isPresented)
    }

    /// The audit on PR #4597: a failure closed away from the Library, then a kill before the Library, owes the drawer to
    /// the next launch without holding it back, so Done with nothing picked there plays the Welcome sample.
    func testAFailedFriendFileClosedElsewhereThenAKillOwesTheNextLaunchADrawerThatPlaysTheWelcomeSample() async throws {
        let defaults = try freshDefaults()
        let drawer = try makeDrawer(defaults: defaults, log: FollowLog())
        drawer.noteLaunch(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.settleFirstRun(at: .elsewhere)
        drawer.friendFileArrived()
        drawer.friendFileFailed(at: .elsewhere)
        XCTAssertFalse(drawer.isPresented)
        XCTAssertFalse(defaults.bool(forKey: CatalogDrawerModel.deferredByFriendFileKey), "no friend's item came of it")
        XCTAssertTrue(defaults.bool(forKey: CatalogDrawerModel.owedAfterFriendFileFailedKey))

        // Killed before the Library. The next launch has the Welcome sample in the Library, so it is not empty.
        var started: [(ids: [String], allowsWelcome: Bool)] = []
        let next = try makeDrawer(defaults: defaults, log: FollowLog()) { ids, allowsWelcome in started.append((ids, allowsWelcome)) }
        next.presentIfFirstRun(libraryWasEmptyAtLaunch: false, followedSourceCount: 0)
        XCTAssertTrue(next.isPresented, "still owed")
        XCTAssertFalse(defaults.bool(forKey: CatalogDrawerModel.owedAfterFriendFileFailedKey), "spent as the drawer opens")
        next.finish()
        next.didDismiss()
        await next.playFirstListenIfRequested()
        XCTAssertEqual(started.map(\.allowsWelcome), [true], "no friend's item is in the Library, so the Welcome sample may play")
    }

    /// #3801: a failure that lands before the root view has noted the launch is not replayed as an arrival.
    func testAFriendFileThatFailedBeforeTheRootViewAppearedDoesNotHoldTheDrawerBack() throws {
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog())
        drawer.friendFileArrived()
        drawer.friendFileFailed(at: .library)
        drawer.noteLaunch(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.settleFirstRun(at: .library)
        XCTAssertTrue(drawer.isPresented, "nothing is waiting on a friend's item")
    }

    /// #3801: a failure with no drawer withdrawn (it was not owed, or the listener has picks) changes nothing.
    func testAFailedFriendFileWithNoDrawerOwedChangesNothing() throws {
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog())
        drawer.noteLaunch(libraryWasEmptyAtLaunch: false, followedSourceCount: 3)
        drawer.settleFirstRun(at: .library)
        drawer.friendFileFailed(at: .library)
        XCTAssertFalse(drawer.isPresented)
    }

    /// #4834: an item the listener opened themselves while a friend's link waited is not the friend's item, so that link
    /// failing still brings the drawer back and Done plays the Welcome sample.
    func testAFailedFriendLinkAfterTheListenerOpenedTheirOwnItemBringsTheDrawerBackAndDonePlays() async throws {
        var started: [(ids: [String], allowsWelcome: Bool)] = []
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog()) { ids, allowsWelcome in started.append((ids, allowsWelcome)) }
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.friendFileArrived()
        drawer.didDismiss()
        drawer.listenerMoved(to: .item)
        drawer.listenerMoved(to: .elsewhere)

        drawer.friendFileFailed(at: .elsewhere)
        drawer.listenerMoved(to: .library)

        XCTAssertTrue(drawer.isPresented)
        drawer.finish()
        drawer.didDismiss()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started.map(\.allowsWelcome), [true])
    }

    /// #4672 PR 3: the item a friend's file opened on a first launch is remembered as the arrival item, once; an
    /// item opened with no friend's file waiting, or a second friend's item, never replaces it.
    func testOnlyTheFirstFriendItemOfAFirstLaunchIsRememberedAsTheArrivalItem() throws {
        let defaults = try freshDefaults()
        let drawer = try makeDrawer(defaults: defaults, log: FollowLog())
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.friendFileArrived()
        drawer.didDismiss()
        drawer.friendItemOpened("friend-episode")
        drawer.friendItemOpened("second-friend-item")
        XCTAssertEqual(FirstLaunchArrival(defaults: defaults).itemId, "friend-episode")

        // A friend's link that arrives while the first-run drawer still shows picks opens its item underneath it.
        let underPicks = try freshDefaults()
        let picking = try makeDrawer(defaults: underPicks, log: FollowLog())
        picking.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        picking.friendFileArrived()
        picking.friendItemOpened("pasted-link-episode")
        XCTAssertEqual(FirstLaunchArrival(defaults: underPicks).itemId, "pasted-link-episode")

        let returning = try freshDefaults()
        let notFirstLaunch = try makeDrawer(defaults: returning, log: FollowLog())
        notFirstLaunch.friendItemOpened("friend-episode")
        XCTAssertNil(FirstLaunchArrival(defaults: returning).itemId, "no first-launch drawer was owed, so this is not an arrival")
    }

    /// #4834: the drawer comes back only once the failure sheet has fully left (its `onDismiss`), never on the close that
    /// starts it: a sheet presented while the old one is still dismissing is dropped by SwiftUI. A Try Again that is
    /// refused, and a banner after the sheet closed, are told the same way.
    func testTheFailedLinkNoticeReachesTheDrawerOnlyAfterTheSheetHasLeft() throws {
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog())
        let presenter = try XCTUnwrap(drawer.packetOpenFailures)
        presenter.onCloseNotice = { [weak drawer] in drawer?.friendFileFailed(at: .library) }
        drawer.noteLaunch(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.friendFileArrived()
        drawer.settleFirstRun(at: .library)
        XCTAssertFalse(drawer.isPresented)

        presenter.present(PacketOpenFailureSheetContent(row: .offline), retry: {}, endsOpen: true)
        presenter.close()
        XCTAssertFalse(drawer.isPresented, "the sheet is still leaving")

        presenter.sheetDismissed()
        XCTAssertTrue(drawer.isPresented, "the sheet is gone: the drawer comes back")
    }

    func testARefusedFileAfterTryAgainTellsTheDrawerOnceTheSheetHasLeft() throws {
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog())
        let presenter = try XCTUnwrap(drawer.packetOpenFailures)
        presenter.onCloseNotice = { [weak drawer] in drawer?.friendFileFailed(at: .library) }
        drawer.noteLaunch(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        drawer.friendFileArrived()
        drawer.settleFirstRun(at: .library)

        presenter.present(PacketOpenFailureSheetContent(row: .offline), retry: {}, endsOpen: true)
        presenter.tryAgain()
        let since = presenter.openToken
        presenter.present(PacketOpenFailureSheetContent(row: .expired), retry: nil)
        presenter.close()
        presenter.sheetDismissed()
        XCTAssertFalse(drawer.isPresented, "the refused file's open has not ended yet")

        presenter.openEnded(opened: false, since: since)
        XCTAssertTrue(drawer.isPresented, "the open ended with nothing to show: the drawer comes back")
    }

    // MARK: The first-launch "Got a link from a friend?" card (#3782)

    private var friendLink: String { "https://\(ShareLinkURL.shareHosts[0])/l/\(String(repeating: "ab12", count: 8))#\(ShareLinkSealing.Key.random().fragment)" }

    /// The card shows on the first-launch opening while the Library holds no friend's packet, never on a later visit.
    func testTheCardShowsOnTheFirstLaunchOpeningOnlyWhileTheLibraryHoldsNoFriendsPacket() async throws {
        let empty = try makeDrawer(defaults: try freshDefaults(), log: FollowLog(), libraryHoldsFriendPacket: { false })
        XCTAssertFalse(empty.showsFriendLinkCard)
        empty.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        try await pollUntil(timeout: .seconds(30)) { empty.showsFriendLinkCard }
        XCTAssertTrue(empty.showsFriendLinkCard)

        let holding = try makeDrawer(defaults: try freshDefaults(), log: FollowLog(), libraryHoldsFriendPacket: { true })
        holding.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        try await pollUntil(timeout: .milliseconds(300)) { holding.showsFriendLinkCard }
        XCTAssertFalse(holding.showsFriendLinkCard, "a packet is already in the Library")

        let later = try makeDrawer(defaults: try freshDefaults(), log: FollowLog(), libraryHoldsFriendPacket: { false })
        later.present()
        try await pollUntil(timeout: .milliseconds(300)) { later.showsFriendLinkCard }
        XCTAssertFalse(later.showsFriendLinkCard, "opened from Following, not the first-launch opening")
    }

    /// A friend's file arriving while the card shows takes it away.
    func testAFriendsFileArrivingHidesTheCard() async throws {
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog(), libraryHoldsFriendPacket: { false })
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        try await pollUntil { drawer.showsFriendLinkCard }
        drawer.friendFileArrived()
        XCTAssertFalse(drawer.showsFriendLinkCard)
    }

    /// Paste of a share link: told to the first-launch order as a friend's file (an untouched drawer withdraws), then opened.
    func testPastingAShareLinkWithdrawsTheUntouchedDrawerAndOpensTheLink() async throws {
        var opened: [URL] = []
        let drawer = try makeDrawer(
            defaults: try freshDefaults(), log: FollowLog(), libraryHoldsFriendPacket: { false }, openFriendLink: { opened.append($0) })
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        try await pollUntil { drawer.showsFriendLinkCard }
        let link = friendLink

        drawer.pasteIntoFriendLinkCard("Sam sent you Margins: \(link)")

        XCTAssertEqual(opened, [URL(string: link)!])
        XCTAssertFalse(drawer.isPresented, "withdrawn so the friend's item comes first")
        XCTAssertNil(drawer.friendLinkNote)
    }

    /// Paste of a link when the drawer has picks: the sheet stays and Done plays nothing over the friend's item.
    func testPastingAShareLinkIntoADrawerWithPicksLeavesTheSheetUp() async throws {
        var opened: [URL] = []
        var started: [[String]] = []
        let drawer = try makeDrawer(
            defaults: try freshDefaults(), log: FollowLog(), startFirstListen: { ids, _ in started.append(ids) },
            libraryHoldsFriendPacket: { false }, openFriendLink: { opened.append($0) })
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        await drawer.load()
        drawer.toggleFollow(try XCTUnwrap(drawer.entries.first))

        drawer.pasteIntoFriendLinkCard(friendLink)

        XCTAssertEqual(opened.count, 1)
        XCTAssertTrue(drawer.isPresented, "the listener is choosing")
        drawer.finish()
        drawer.didDismiss()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started, [])
    }

    /// Paste of anything else (the join page, an article, nothing): the sheet stays, nothing opens, one line says why.
    func testPastingSomethingElseOpensNothingAndLeavesALineUntilTheNextPaste() async throws {
        var opened: [URL] = []
        let drawer = try makeDrawer(
            defaults: try freshDefaults(), log: FollowLog(), libraryHoldsFriendPacket: { false }, openFriendLink: { opened.append($0) })
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        try await pollUntil { drawer.showsFriendLinkCard }

        for pasted: String? in ["https://spokenmargins.com/join", "https://example.com/article", nil] {
            drawer.pasteIntoFriendLinkCard(pasted)
            XCTAssertEqual(drawer.friendLinkNote, FirstLaunchFriendLinkCard.notAFriendLinkLine)
            XCTAssertTrue(drawer.isPresented)
        }
        XCTAssertEqual(opened, [])

        drawer.pasteIntoFriendLinkCard(friendLink)
        XCTAssertNil(drawer.friendLinkNote, "the next paste clears the line")
        XCTAssertEqual(opened.count, 1)
    }

    /// #3801 meets this card: a pasted link that fails brings the withdrawn drawer back, with the card.
    func testAPastedLinkThatFailsBringsTheDrawerAndTheCardBack() async throws {
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog(), libraryHoldsFriendPacket: { false })
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        try await pollUntil { drawer.showsFriendLinkCard }
        drawer.pasteIntoFriendLinkCard(friendLink)
        drawer.didDismiss()

        drawer.friendFileFailed(at: .library)

        XCTAssertTrue(drawer.isPresented)
        try await pollUntil { drawer.showsFriendLinkCard }
        XCTAssertTrue(drawer.showsFriendLinkCard)
    }

    /// A pasted link that fails while the drawer has picks (it never withdrew): the card returns for another paste, and
    /// Done plays the pick again because no friend's item arrived.
    func testAPastedLinkThatFailsOverADrawerWithPicksBringsTheCardBackAndDonePlaysAgain() async throws {
        var started: [[String]] = []
        let drawer = try makeDrawer(
            defaults: try freshDefaults(), log: FollowLog(), startFirstListen: { ids, _ in started.append(ids) },
            libraryHoldsFriendPacket: { false })
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        await drawer.load()
        try await pollUntil { drawer.showsFriendLinkCard }
        drawer.toggleFollow(try XCTUnwrap(drawer.entries.first))
        drawer.pasteIntoFriendLinkCard(friendLink)
        XCTAssertFalse(drawer.showsFriendLinkCard)
        XCTAssertTrue(drawer.isPresented, "the listener has a pick, so the sheet stays")

        drawer.friendFileFailed(at: .library)

        try await pollUntil { drawer.showsFriendLinkCard }
        XCTAssertTrue(drawer.showsFriendLinkCard, "another paste is possible")
        drawer.finish()
        drawer.didDismiss()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started.count, 1, "no friend's item arrived, so Done plays the pick")
    }

    func testADrawerWithPicksStaysButDonePlaysNothingOverTheFriendsItem() async throws {
        let log = FollowLog()
        var started: [[String]] = []
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: log) { ids, _ in started.append(ids) }
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        await drawer.load()
        drawer.toggleFollow(try XCTUnwrap(drawer.entries.first))
        drawer.friendFileArrived()
        XCTAssertTrue(drawer.isPresented, "the listener is choosing")
        drawer.finish()
        drawer.didDismiss()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started, [])
    }

    func testUpgradedLibraryReachesTheDrawerFromFollowingOnly() throws {
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog())
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: false, followedSourceCount: 0)
        XCTAssertFalse(drawer.isPresented)
        drawer.present()
        XCTAssertTrue(drawer.isPresented)
    }

    // MARK: Search by name (#471)

    private func searcher(pause: Duration = .milliseconds(10), answer: @escaping @Sendable (URL) throws -> Data) -> PodcastNameSearch {
        PodcastNameSearch(resolver: ITunesSearchSourceResolver { url, _ in (200, try answer(url)) }, pause: pause)
    }

    nonisolated private static func iTunesResponse(_ shows: [(id: Int, title: String, feed: String?)]) -> Data {
        let results = shows.map { show in
            let feed = show.feed.map { #","feedUrl":"\#($0)""# } ?? ""
            return #"{"collectionId":\#(show.id),"collectionName":"\#(show.title)","artistName":"Studio"\#(feed)}"#
        }.joined(separator: ",")
        return Data(#"{"resultCount":\#(shows.count),"results":[\#(results)]}"#.utf8)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        try await pollUntil { condition() }
    }

    func testSearchingByNameShowsTheMatchingShowFirstAndOneTapFollowsIt() async throws {
        let log = FollowLog()
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: log, searcher: searcher { _ in
            Self.iTunesResponse([
                (1, "Fork Lore", "https://forklore.example/feed.xml"),
                (2, "Hard Fork", "https://hardfork.example/feed.xml"),
            ])
        })
        await drawer.load()
        drawer.selectedSubject = drawer.subjects.first?.id
        XCTAssertFalse(drawer.showsSearchResults)

        drawer.searchText = "hard fork"
        try await waitFor { drawer.searchResults != nil }
        XCTAssertTrue(drawer.showsSearchResults, "results replace the subject list")
        let top = try XCTUnwrap(drawer.searchResults?.first)
        XCTAssertEqual(top.title, "Hard Fork", "the exact title comes first")

        drawer.followSearchResult(top)
        drawer.followSearchResult(top) // a second tap while following does nothing
        try await waitFor { drawer.state(for: top) == .followed }
        XCTAssertEqual(drawer.state(for: top), .followed)
        XCTAssertEqual(log.feeds, ["https://hardfork.example/feed.xml"], "one subscription")
        XCTAssertEqual(log.subscriptions.count, 1)
    }

    func testAShowWithNoPublicFeedIsListedWithItsReasonAndCannotBeFollowed() async throws {
        let log = FollowLog()
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: log, searcher: searcher { _ in
            Self.iTunesResponse([(7, "Exclusive Show", nil), (8, "Open Show", "https://open.example/feed.xml")])
        })
        await drawer.load()
        drawer.searchText = "exclusive show"
        try await waitFor { drawer.searchResults != nil }
        let show = try XCTUnwrap(drawer.searchResults?.first)
        XCTAssertNil(show.feed)
        XCTAssertEqual(show.reason, "No public feed: this show is exclusive to another app")
        let open = try XCTUnwrap(drawer.searchResults?.last)

        drawer.followSearchResult(show)
        XCTAssertNil(drawer.state(for: show))
        // A later follow on the same main actor: once it has landed, a follow the first tap wrongly started would have
        // run too. A fixed 100 ms passed for a follow slower than that (#4313).
        drawer.followSearchResult(open)
        try await waitFor { drawer.state(for: open) == .followed }
        XCTAssertEqual(log.feeds, ["https://open.example/feed.xml"], "only the show with a feed was followed")
        XCTAssertNil(drawer.state(for: show))
    }

    func testANetworkFailureShowsAMessageAndLeavesTheSubjectListUsable() async throws {
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog(), searcher: searcher { _ in
            throw URLError(.notConnectedToInternet)
        })
        await drawer.load()
        let subjectEntries = drawer.entries

        drawer.searchText = "hard fork"
        try await waitFor { drawer.searchError != nil }
        XCTAssertEqual(drawer.searchError, PodcastNameSearch.networkFailureMessage)
        XCTAssertNil(drawer.searchResults)
        XCTAssertFalse(drawer.showsSearchResults, "the subject list stays on screen")
        XCTAssertEqual(drawer.entries, subjectEntries)
        XCTAssertFalse(subjectEntries.isEmpty)
    }

    func testClearingTheSearchReturnsToTheSubjectTheListenerWasOn() async throws {
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog(), searcher: searcher { _ in
            Self.iTunesResponse([(1, "Hard Fork", "https://hardfork.example/feed.xml")])
        })
        await drawer.load()
        let subject = try XCTUnwrap(drawer.subjects.dropFirst().first?.id)
        drawer.selectedSubject = subject
        let entries = drawer.entries

        drawer.searchText = "hard fork"
        try await waitFor { drawer.searchResults != nil }
        XCTAssertTrue(drawer.showsSearchResults)

        drawer.searchText = ""
        XCTAssertFalse(drawer.showsSearchResults)
        XCTAssertNil(drawer.searchResults)
        XCTAssertEqual(drawer.selectedSubject, subject)
        XCTAssertEqual(drawer.entries, entries)
    }

    func testOneCharacterDoesNotSearch() async throws {
        let requests = RequestCount()
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog(), searcher: searcher { _ in
            requests.add()
            return Self.iTunesResponse([])
        })
        drawer.searchText = "h"
        // No wait (#4313): the drawer turns one character away before any search task exists, so a search that started
        // shows at once as isSearchPending, which carries this test; the request count only says none went out yet.
        XCTAssertEqual(requests.value, 0)
        XCTAssertFalse(drawer.isSearching)
        XCTAssertFalse(drawer.isSearchPending)
    }

    // MARK: Playing an episode found by search (#5449)

    private final class EpisodeLog {
        var added: [Int] = []
        var played: [String] = []
        var reported: [(title: String, itemId: String)] = []
    }

    /// Holds an add until the test lets it land, so the test decides what happens first without a clock.
    private final class AddGate {
        private var waiter: CheckedContinuation<Void, Never>?
        private var isOpen = false
        var isWaiting: Bool { waiter != nil }
        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiter = $0 }
        }
        func open() {
            isOpen = true
            waiter?.resume()
            waiter = nil
        }
    }

    private func episodeActions(
        _ log: EpisodeLog, gate: AddGate? = nil, outcome: @escaping (EpisodeSearchResult) -> CatalogEpisodeAddOutcome
    ) -> CatalogDrawerEpisodeActions {
        CatalogDrawerEpisodeActions(
            add: { episode in
                log.added.append(episode.trackId)
                await gate?.wait()
                return outcome(episode)
            },
            play: { log.played.append($0) },
            reportAdded: { log.reported.append(($0, $1)) }
        )
    }

    private static let jensen = EpisodeSearchResult(
        trackId: 1000803695211, title: "Trump's Mission to Get Jensen Huang Back at Nvidia", showName: "Hard Fork",
        link: "https://podcasts.apple.com/us/podcast/trumps-mission/id1528594034?i=1000803695211")
    private static let maths = EpisodeSearchResult(
        trackId: 1000804370450, title: "How A.I. Is Transforming Mathematics", showName: "Hard Fork",
        link: "https://podcasts.apple.com/us/podcast/how-ai/id1528594034?i=1000804370450")

    /// Design test 7: at first run, a show picked and then an episode tapped. The episode plays once the drawer has
    /// closed, and neither the first listen (the pick's newest episode) nor the Welcome sample starts over it.
    func testAnEpisodeTappedAtFirstRunPlaysAfterTheDrawerClosesAndNothingElseStarts() async throws {
        let log = FollowLog(), episodes = EpisodeLog()
        var started: [[String]] = []
        let defaults = try freshDefaults()
        let drawer = try makeDrawer(defaults: defaults, log: log, startFirstListen: { ids, _ in started.append(ids) },
                                    episodes: episodeActions(episodes) { .landed(itemId: "item-\($0.trackId)", title: $0.title) })
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        await drawer.load()
        let pick = try XCTUnwrap(drawer.entries.first)
        drawer.toggleFollow(pick)

        drawer.playSearchEpisode(Self.jensen)
        XCTAssertEqual(drawer.episodeAdds[Self.jensen.trackId], .adding)
        try await waitFor { !drawer.isPresented }
        XCTAssertEqual(episodes.played, [], "nothing starts while the sheet is still closing")

        drawer.didDismiss()
        await drawer.playFirstListenIfRequested()

        XCTAssertEqual(episodes.played, ["item-1000803695211"], "the tapped episode plays, once")
        XCTAssertEqual(started, [], "the first listen does not start over it")
        XCTAssertEqual(episodes.reported.count, 0)
        XCTAssertTrue(defaults.bool(forKey: CatalogDrawerModel.seenKey), "the first-run opening is spent")
        try await waitFor { log.feeds.count == 1 }
        XCTAssertEqual(log.feeds, [pick.feedURL], "the show followed before the tap stays followed")
    }

    /// Design test 8: a failed add stays in the drawer, under its row, and plays nothing; a second tap tries again.
    func testAFailedEpisodeAddStaysInTheDrawerWithItsReason() async throws {
        let episodes = EpisodeLog()
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog(),
                                    episodes: episodeActions(episodes) { _ in .failed("x") })
        drawer.present()

        drawer.playSearchEpisode(Self.jensen)
        try await waitFor { drawer.episodeAdds[Self.jensen.trackId] == .failed("x") }

        XCTAssertTrue(drawer.isPresented)
        XCTAssertFalse(drawer.isAddingEpisode, "the other rows are tappable again")
        XCTAssertEqual(episodes.played, [])
        drawer.playSearchEpisode(Self.jensen)
        try await waitFor { episodes.added.count == 2 }
    }

    /// Design test 8: closed while the add runs, the play wish goes with the drawer. The item still lands and is reported
    /// added; nothing plays.
    func testClosingTheDrawerWhileAnEpisodeIsAddedReportsItAddedAndPlaysNothing() async throws {
        let episodes = EpisodeLog(), gate = AddGate()
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog(),
                                    episodes: episodeActions(episodes, gate: gate) { .landed(itemId: "item-\($0.trackId)", title: $0.title) })
        drawer.present()
        drawer.playSearchEpisode(Self.jensen)
        try await waitFor { gate.isWaiting }

        drawer.finish()
        drawer.didDismiss()
        gate.open()
        try await waitFor { !episodes.reported.isEmpty }

        XCTAssertEqual(episodes.reported.map(\.itemId), ["item-1000803695211"])
        XCTAssertEqual(episodes.reported.map(\.title), [Self.jensen.title])
        XCTAssertEqual(episodes.played, [])
    }

    /// Two taps add once: the row ignores taps while adding, and every other episode row waits for it.
    func testWhileOneEpisodeIsAddedOtherTapsAreIgnored() async throws {
        let episodes = EpisodeLog(), gate = AddGate()
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog(),
                                    episodes: episodeActions(episodes, gate: gate) { .landed(itemId: "item-\($0.trackId)", title: $0.title) })
        drawer.present()
        drawer.playSearchEpisode(Self.jensen)
        drawer.playSearchEpisode(Self.jensen)
        drawer.playSearchEpisode(Self.maths)
        try await waitFor { gate.isWaiting }
        XCTAssertEqual(episodes.added, [Self.jensen.trackId])
        gate.open()
        try await waitFor { !drawer.isPresented }
        drawer.didDismiss()
        XCTAssertEqual(episodes.played, ["item-1000803695211"])
    }

    /// A new search clears a failure's caption and any "Show all", and the drawer lists both sections.
    func testANewSearchClearsCaptionsAndExpansion() async throws {
        let episodes = EpisodeLog()
        let showsAnswer = Self.iTunesResponse((1...4).map { ($0, "Hard Fork \($0)", "https://hf\($0).example/feed.xml") })
        let episodeAnswer = Data(#"{"results":[{"trackId":7,"trackName":"Hard Fork Jensen","collectionName":"Hard Fork","trackViewUrl":"https://podcasts.apple.com/us/podcast/x/id1?i=7","feedUrl":"https://hf.example/feed.xml"}]}"#.utf8)
        let fetch: SourceHTTPFetch = { url, _ in
            let entity = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "entity" }?.value
            return (200, entity == "podcastEpisode" ? episodeAnswer : showsAnswer)
        }
        let search = PodcastNameSearch(resolver: ITunesSearchSourceResolver(fetch: fetch), episodes: ITunesEpisodeSearch(fetch: fetch),
                                       pause: .milliseconds(10))
        let drawer = try makeDrawer(defaults: try freshDefaults(), log: FollowLog(), searcher: search,
                                    episodes: episodeActions(episodes) { _ in .failed("x") })
        drawer.present()
        drawer.searchText = "hard fork"
        try await waitFor { drawer.searchAnswer != nil }
        XCTAssertEqual(drawer.searchSections.map(\.kind), [.shows, .episodes])
        XCTAssertEqual(drawer.searchSections.first?.showAllTitle, "Show all 4 shows")
        drawer.showAll(.shows)
        XCTAssertEqual(drawer.searchSections.first?.shows.count, 4)
        drawer.playSearchEpisode(Self.jensen)
        try await waitFor { drawer.episodeAdds[Self.jensen.trackId] == .failed("x") }

        drawer.searchText = "hard fork jensen"
        XCTAssertEqual(drawer.expandedSections, [])
        XCTAssertNil(drawer.episodeAdds[Self.jensen.trackId])
    }

    private final class RequestCount: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    // MARK: Packs (#4285, PRs 7–9)

    /// A gate the test opens, so a follow or a snapshot read waits on the test's state, never on the clock.
    @MainActor private final class Gate {
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private(set) var isOpen = false
        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { continuations.append($0) }
        }
        func open() {
            isOpen = true
            continuations.forEach { $0.resume() }
            continuations = []
        }
    }

    private final class PackLog {
        var hidden: [String] = []         // feed URLs hidden, in order
        var shownAgain: [String] = []
        var unfollowed: [String] = []
        var quietFollows: [String] = []
        var refreshes = 0
        var snapshot = NotForMeSnapshot.empty
    }

    private func packActions(_ packLog: PackLog, log: FollowLog, snapshotGate: Gate? = nil) -> CatalogDrawerPackActions {
        CatalogDrawerPackActions(
            followQuietly: { feedURL in
                packLog.quietFollows.append(feedURL)
                log.feeds.append(feedURL)
                let sourceId = "source-\(log.feeds.count)"
                log.subscriptions.append(FeedSubscription(
                    id: "subscription-\(log.feeds.count)",
                    source: SourceIdentity(id: sourceId, kind: .podcastFeed, canonicalURL: feedURL, host: URL(string: feedURL)?.host ?? "")))
                return sourceId
            },
            refreshAfterBatch: { packLog.refreshes += 1 },
            notForMe: {
                await snapshotGate?.wait()
                return packLog.snapshot
            },
            currentNotForMe: { packLog.snapshot },
            hiddenSources: { [] },
            hide: { entry, _ in
                packLog.hidden.append(entry.feedURL)
                if let key = SourceCatalog.feedKey(entry.feedURL) { packLog.snapshot.hiddenFeedKeys.insert(key) }
            },
            showAgain: { feedURL in
                packLog.shownAgain.append(feedURL)
                if let key = SourceCatalog.feedKey(feedURL) { packLog.snapshot.hiddenFeedKeys.remove(key) }
            },
            unfollow: { feedURL, _ in
                packLog.unfollowed.append(feedURL)
                let key = SourceCatalog.feedKey(feedURL)
                log.subscriptions.removeAll { SourceCatalog.feedKey($0.source.canonicalURL) == key }
                return true
            }
        )
    }

    private func packDrawer(
        log: FollowLog, packLog: PackLog, snapshotGate: Gate? = nil,
        follow: (@MainActor (String) async throws -> String)? = nil,
        startFirstListen: (@MainActor ([String], Bool) async -> Void)? = nil,
        episodes: CatalogDrawerEpisodeActions? = nil,
        guidedListen: (@MainActor (String) async -> Bool)? = nil,
        taste: CatalogDrawerTasteActions? = nil
    ) throws -> CatalogDrawerModel {
        let bundled = try XCTUnwrap(Bundle.main.url(forResource: "catalog", withExtension: "json"))
        let cache = FileManager.default.temporaryDirectory.appending(path: "catalog-packs-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: cache) }
        let store = SourceCatalogStore(bundledCatalogURL: bundled, cacheDirectory: cache) { _, _ in throw URLError(.notConnectedToInternet) }
        let defaultFollow: @MainActor (String) async throws -> String = { feedURL in
            if log.failing { throw URLError(.timedOut) }
            log.feeds.append(feedURL)
            let sourceId = "source-\(log.feeds.count)"
            log.subscriptions.append(FeedSubscription(
                id: "subscription-\(log.feeds.count)",
                source: SourceIdentity(id: sourceId, kind: .podcastFeed, canonicalURL: feedURL, host: URL(string: feedURL)?.host ?? "")))
            return sourceId
        }
        return CatalogDrawerModel(
            store: store, defaults: try freshDefaults(),
            subscriptions: { log.subscriptions },
            follow: follow ?? defaultFollow,
            startFirstListen: startFirstListen,
            packs: packActions(packLog, log: log, snapshotGate: snapshotGate),
            episodes: episodes,
            guidedListen: guidedListen,
            taste: taste
        )
    }

    func testTheBundledCatalogOpensOnPacksAndAHiddenSourceNeverShowsEvenWhenTheSnapshotIsSlow() async throws {
        let log = FollowLog(), packLog = PackLog(), gate = Gate()
        let drawer = try packDrawer(log: log, packLog: packLog, snapshotGate: gate)
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        // Hide the first source of the first pack, as a slow store would report it.
        let bundled = try JSONDecoder().decode(SourceCatalog.self, from: Data(contentsOf: try XCTUnwrap(Bundle.main.url(forResource: "catalog", withExtension: "json"))))
        let firstPack = try XCTUnwrap(bundled.packs?.first)
        let hiddenId = try XCTUnwrap(firstPack.entryIds.first)
        packLog.snapshot = NotForMeSnapshot(hiddenEntryIds: [hiddenId])

        let loading = Task { await drawer.load() }
        await Task.yield()
        XCTAssertNil(drawer.catalog, "nothing is published before the snapshot is read")
        XCTAssertTrue(drawer.entries.isEmpty)
        gate.open()
        await loading.value

        XCTAssertEqual(drawer.selectedChip, .packs, "the first opening starts on Packs, chosen when the catalog arrived")
        XCTAssertTrue(drawer.showsPacksChip)
        XCTAssertFalse(drawer.entries.contains { $0.id == hiddenId }, "hidden from Top")
        for pack in drawer.visiblePacks {
            XCTAssertFalse(drawer.visibleSources(of: pack).contains { $0.id == hiddenId }, "hidden from every pack")
        }
        XCTAssertEqual(drawer.hiddenCount, 0, "a hide by entry id alone has no feed key in this fake")
        drawer.selectedSubject = "news"
        XCTAssertEqual(drawer.selectedChip, .subject("news"))
        drawer.present()
        XCTAssertEqual(drawer.selectedChip, .packs, "every opening resets to Packs")

        // A hide made elsewhere since (the Show screen) shows at the next opening, without a second load.
        let other = try XCTUnwrap(drawer.entries.first)
        packLog.snapshot.hiddenEntryIds.insert(other.id)
        drawer.present()
        XCTAssertFalse(drawer.entries.contains { $0.id == other.id }, "the snapshot is read again at each opening")
    }

    func testFollowingLoadingTheCatalogFirstStillReadsHidesBeforeAnythingDraws() async throws {
        let log = FollowLog(), packLog = PackLog()
        let drawer = try packDrawer(log: log, packLog: packLog)
        let bundled = try JSONDecoder().decode(SourceCatalog.self, from: Data(contentsOf: try XCTUnwrap(Bundle.main.url(forResource: "catalog", withExtension: "json"))))
        let hiddenId = try XCTUnwrap(bundled.entries(forSubject: nil).first?.id)
        packLog.snapshot = NotForMeSnapshot(hiddenEntryIds: [hiddenId])
        await drawer.loadSnapshot() // Following's tags, before the drawer ever opens
        XCTAssertNotNil(drawer.catalog)
        XCTAssertFalse(drawer.entries.contains { $0.id == hiddenId })
    }

    func testFollowAllFollowsThePackInOrderOnceAndASecondTapDoesNothing() async throws {
        let log = FollowLog(), packLog = PackLog(), gate = Gate()
        // The first follow waits on the gate, so the batch is still in flight at the second tap.
        let drawer = try packDrawer(log: log, packLog: packLog, follow: { feedURL in
            await gate.wait()
            log.feeds.append(feedURL)
            log.subscriptions.append(FeedSubscription(id: "sub-first", source: SourceIdentity(
                id: "source-first", kind: .podcastFeed, canonicalURL: feedURL, host: URL(string: feedURL)?.host ?? "")))
            return "source-first"
        })
        await drawer.load()
        let pack = try XCTUnwrap(drawer.visiblePacks.first)
        let order = drawer.visibleSources(of: pack)
        XCTAssertEqual(drawer.buttonState(for: pack), .followAll(order.count))

        drawer.followAll(pack)
        XCTAssertEqual(drawer.buttonState(for: pack), .following)
        drawer.followAll(pack)
        try await waitFor { packLog.quietFollows.count == order.count - 1 }
        gate.open()
        try await waitFor { drawer.buttonState(for: pack) == .followedAll(order.count) }
        try await waitFor { packLog.refreshes == 1 }

        XCTAssertEqual(log.feeds.count, order.count, "one follow per source, however many taps")
        XCTAssertEqual(Set(log.feeds), Set(order.map(\.feedURL)))
        XCTAssertEqual(packLog.quietFollows, order.dropFirst().map(\.feedURL), "the rest follow quietly, in §2f order")
        XCTAssertEqual(order.first?.contentKind, .podcast, "Done's first listen is a podcast")
    }

    func testDoneWaitsForTheFirstPickOnly() async throws {
        let log = FollowLog(), packLog = PackLog(), never = Gate()
        var started: [[String]] = []
        var calls = 0
        let drawer = try packDrawer(log: log, packLog: packLog, follow: { _ in
            calls += 1
            if calls == 1 { return "source-first" }
            await never.wait() // a second pick that never lands
            return "source-never"
        }, startFirstListen: { ids, _ in started.append(ids) })
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        await drawer.load()
        drawer.selectedSubject = nil
        let picks = Array(drawer.entries.prefix(2))
        drawer.toggleFollow(picks[0])
        drawer.toggleFollow(picks[1])
        drawer.finish()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started, [["source-first"]], "Done didn't wait for the second follow")
        never.open()
    }

    func testWhenTheFirstPickFailsDonePlaysTheSecond() async throws {
        let log = FollowLog(), packLog = PackLog()
        var started: [[String]] = []
        var calls = 0
        let drawer = try packDrawer(log: log, packLog: packLog, follow: { _ in
            calls += 1
            if calls == 1 { throw URLError(.timedOut) }
            return "source-second"
        }, startFirstListen: { ids, _ in started.append(ids) })
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        await drawer.load()
        drawer.selectedSubject = nil
        let picks = Array(drawer.entries.prefix(2))
        drawer.toggleFollow(picks[0])
        drawer.toggleFollow(picks[1])
        drawer.finish()
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(started, [["source-second"]])
    }

    func testPackRowNotForMeUnfollowsHidesAndReordersAndUndoRestoresBoth() async throws {
        let log = FollowLog(), packLog = PackLog()
        let drawer = try packDrawer(log: log, packLog: packLog)
        await drawer.load()
        let pack = try XCTUnwrap(drawer.visiblePacks.first)
        let before = drawer.visibleSources(of: pack)
        let target = try XCTUnwrap(before.first)
        drawer.toggleFollow(target)
        try await waitFor { drawer.state(for: target) == .followed }

        drawer.notForMeFromPack(target)
        try await waitFor { drawer.toast != nil }
        XCTAssertEqual(packLog.unfollowed, [target.feedURL], "unfollowed first")
        XCTAssertEqual(packLog.hidden, [target.feedURL], "then hidden")
        XCTAssertEqual(drawer.toast?.message, "No more \(target.title).")
        XCTAssertFalse(drawer.visibleSources(of: pack).contains { $0.id == target.id }, "the row leaves the pack")
        XCTAssertEqual(drawer.hiddenCount, 1)
        XCTAssertGreaterThan(drawer.visiblePacks.count, 1)
        XCTAssertNotEqual(drawer.visiblePacks.first?.id, pack.id, "a pack with a hidden source moves below packs with none")

        drawer.undoToast()
        try await waitFor { drawer.state(for: target) == .followed }
        XCTAssertEqual(packLog.shownAgain, [target.feedURL])
        XCTAssertEqual(drawer.hiddenCount, 0)
        XCTAssertEqual(drawer.visibleSources(of: pack).map(\.id), before.map(\.id), "back in its place")
    }

    // MARK: A taster the Library already holds (#6919)

    /// A saved article keeps its address in the external reference and has no source URL: ▶ added it a second time.
    func testATasterOfASavedArticleUsesThatItemAndPutsItsStopThere() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "taster-saved-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(),
                                  databaseURLOverride: root.appendingPathComponent("Library.sqlite"))
        let store = try model.requireStore()
        let quote = "the passage the taster quotes, word for word"
        // Saved another way than the catalog writes it: `http`, no "www.", a tracking parameter.
        try store.saveItem(Item(
            id: "saved-article", title: "Saved", mediaType: "text", text: "Before it, \(quote), and after it.",
            externalReference: "http://example.com/p/one?utm_source=share", status: "ready", externalReferenceType: "url"))
        _ = try await model.reloadLibraryRowsOffMain(store: store)
        let listing = CatalogTasterListing(
            pack: SourceCatalogPack(id: "pack", title: "Pack", summary: "", entryIds: []),
            taster: SourceCatalogTaster(url: "https://www.example.com/p/one", title: "Saved", source: "Example",
                                        quote: quote, note: "n", minutes: 10, startPercent: 50),
            source: nil)

        let itemId = try await model.addTaster(listing)

        XCTAssertEqual(itemId, "saved-article")
        XCTAssertEqual(try store.listItemSummaries().map(\.id), ["saved-article"], "no second copy")
        XCTAssertEqual(try store.loadImportedCommentaryLayers(itemId: itemId).filter(\.isStopLayer).count, 1)
    }

    // MARK: Tasters and import's place (#6005)

    private final class TasteLog {
        var tastersAdded: [String] = []
        var tastersPlayed: [(itemId: String, packId: String)] = []
        var libraryHasOwnItems = false
    }

    private func tasteActions(_ tasteLog: TasteLog) -> CatalogDrawerTasteActions {
        CatalogDrawerTasteActions(
            addNewestEpisode: { _, _ in nil },
            addTaster: { listing in
                tasteLog.tastersAdded.append(listing.id)
                return "taster-\(listing.id)"
            },
            playTaster: { itemId, listing in tasteLog.tastersPlayed.append((itemId, listing.id)) },
            isOffline: { false },
            libraryHasOwnItems: { tasteLog.libraryHasOwnItems }
        )
    }

    func testEveryPackOffersItsTasterInPackOrderAndNotForMeHidesItWithItsPackOrSource() async throws {
        let log = FollowLog(), packLog = PackLog(), tasteLog = TasteLog()
        let drawer = try packDrawer(log: log, packLog: packLog, taste: tasteActions(tasteLog))
        await drawer.load()
        let catalog = try XCTUnwrap(drawer.catalog)
        let packs = try XCTUnwrap(catalog.packs)
        XCTAssertEqual(drawer.tasterListings.map(\.id), packs.map(\.id), "one taster per pack, in pack order")
        for pack in drawer.visiblePacks {
            let listing = try XCTUnwrap(drawer.tasterListing(for: pack), pack.id)
            XCTAssertEqual(listing.source?.kind, .articleFeed, "\(pack.id): from one of the pack's own article sources")
        }

        // Not for me on the taster's source hides the taster; its pack stays.
        let first = try XCTUnwrap(packs.first)
        let source = try XCTUnwrap(drawer.tasterListing(for: first)?.source)
        packLog.snapshot = NotForMeSnapshot(hiddenFeedKeys: [try XCTUnwrap(SourceCatalog.feedKey(source.feedURL))])
        drawer.present()
        XCTAssertTrue(drawer.visiblePacks.contains { $0.id == first.id })
        XCTAssertNil(drawer.tasterListing(for: first))
        XCTAssertFalse(drawer.tasterListings.contains { $0.id == first.id })

        // A pack whose every source is hidden is hidden, and its taster with it.
        let second = packs[1]
        packLog.snapshot.hiddenEntryIds = Set(second.entryIds)
        drawer.present()
        XCTAssertFalse(drawer.visiblePacks.contains { $0.id == second.id })
        XCTAssertFalse(drawer.tasterListings.contains { $0.id == second.id })

        // The first taster's writer and the second pack's sources, now hidden, also hide any other pack's taster by one
        // of them: a writer the listener said Not for me to is never offered, whichever pack carries them. That pack
        // itself stays. The bundled catalog shares writers between packs (Your Local Epidemiologist is in two), so the
        // expected list is worked out from the catalog here, not counted as "every pack but two".
        let hiddenFeedKey = try XCTUnwrap(SourceCatalog.feedKey(source.feedURL))
        let hiddenIds = Set(second.entryIds)
        var sharedWriterPacks: [String] = []
        let expected = packs.compactMap { pack -> String? in
            guard pack.id != first.id, pack.id != second.id, let taster = pack.taster else { return nil }
            if let writer = CatalogTasters.sourceEntry(for: taster, in: pack, catalog: catalog),
               hiddenIds.contains(writer.id) || SourceCatalog.feedKey(writer.feedURL) == hiddenFeedKey {
                sharedWriterPacks.append(pack.id)
                return nil
            }
            return pack.id
        }
        XCTAssertEqual(drawer.tasterListings.map(\.id), expected)
        for packId in sharedWriterPacks {
            XCTAssertTrue(drawer.visiblePacks.contains { $0.id == packId }, "\(packId): its own sources still show")
            XCTAssertNil(drawer.tasterListing(for: try XCTUnwrap(drawer.pack(id: packId))), "\(packId): its taster's writer is hidden")
        }
    }

    func testATasterStartsOnceTheDrawerHasClosedAndNothingElsePlays() async throws {
        let log = FollowLog(), packLog = PackLog(), tasteLog = TasteLog()
        var firstListens = 0
        let drawer = try packDrawer(log: log, packLog: packLog, startFirstListen: { _, _ in firstListens += 1 }, taste: tasteActions(tasteLog))
        drawer.presentIfFirstRun(libraryWasEmptyAtLaunch: true, followedSourceCount: 0)
        await drawer.load()
        let listing = try XCTUnwrap(drawer.tasterListings.first)
        drawer.playTaster(listing)
        drawer.playTaster(listing) // a second tap while it starts does nothing
        try await waitFor { !drawer.isPresented }
        XCTAssertTrue(tasteLog.tastersPlayed.isEmpty, "it starts once the sheet has closed")
        drawer.didDismiss()
        XCTAssertEqual(tasteLog.tastersAdded, [listing.id])
        XCTAssertEqual(tasteLog.tastersPlayed.map(\.itemId), ["taster-\(listing.id)"])
        await drawer.playFirstListenIfRequested()
        XCTAssertEqual(firstListens, 0, "neither a pick's episode nor the Welcome starts")
        XCTAssertEqual(log.feeds, [], "tasting follows nothing")
    }

    func testImportRowsWaitUntilTheLibraryHasSomethingOrTheListFailed() async throws {
        let log = FollowLog(), packLog = PackLog(), tasteLog = TasteLog()
        let drawer = try packDrawer(log: log, packLog: packLog, taste: tasteActions(tasteLog))
        await drawer.load()
        XCTAssertFalse(drawer.showsImportRows, "a Library with only the Welcome: search comes before import")
        tasteLog.libraryHasOwnItems = true
        XCTAssertTrue(drawer.showsImportRows)

        tasteLog.libraryHasOwnItems = false
        let failed = CatalogDrawerModel(store: nil, subscriptions: { [] }, follow: { _ in "unused" }, taste: tasteActions(tasteLog))
        await failed.load()
        XCTAssertNotNil(failed.loadError)
        XCTAssertTrue(failed.showsImportRows, "with no show list, import is the way out (#463)")
    }

    func testTheDrawersImportEndsOnTheNewestFromTheFirstShowAsTheResultListsIt() async throws {
        let log = FollowLog(), packLog = PackLog()
        var listened: [String] = []
        let drawer = try packDrawer(log: log, packLog: packLog, guidedListen: { sourceId in listened.append(sourceId); return true })
        log.subscriptions = [
            FeedSubscription(id: "sub-z", source: SourceIdentity(id: "source-zed", kind: .podcastFeed, canonicalURL: "https://z.example/feed", host: "z.example")),
            FeedSubscription(id: "sub-a", source: SourceIdentity(id: "source-alpha", kind: .podcastFeed, canonicalURL: "https://a.example/feed", host: "a.example")),
        ]
        func candidate(_ title: String, _ feed: String) -> SourceCandidate {
            SourceCandidate(id: title, kind: .podcastFeed, contentKind: .podcast, title: title, feed: SourceCandidateFeed(url: feed),
                            confidence: .exact, reason: "opml", resolverId: "opml")
        }
        drawer.present()
        XCTAssertTrue(drawer.canPlayAfterImport)
        let played = await drawer.playNewestAfterImport(followed: [candidate("Zed Show", "https://z.example/feed"), candidate("Alpha Show", "https://a.example/feed")])
        XCTAssertTrue(played)
        XCTAssertEqual(listened, ["source-alpha"], "A to Z, as the result lists them")
        XCTAssertFalse(drawer.isPresented, "the drawer closes on the play")
    }
}

/// A Substack-style RSS feed with one text post, served for any URL on the stubbed session.
private final class SubstackFeedURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.scheme == "https" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url?.host ?? "example.substack.com"
        let data = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel>
        <title>A Writer</title><link>https://\(host)</link><description>Posts</description>
        <item><title>A first post</title><link>https://\(host)/p/a-first-post</link>
        <guid isPermaLink="false">https://\(host)/p/a-first-post</guid>
        <pubDate>Wed, 30 Sep 2026 12:00:00 GMT</pubDate><description>Hello.</description></item>
        </channel></rss>
        """.utf8)
        guard let url = request.url, let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/rss+xml; charset=utf-8", "Content-Length": "\(data.count)"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse)); return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
