import Foundation
import XCTest
@testable import SessionKit
import SessionKitPersistence

final class ListeningSignalCollectorTests: XCTestCase {
    private var root: URL!
    private var store: SQLiteSessionStore!
    private var recorder: ListeningSignalRecorder!
    private let epoch = Date(timeIntervalSince1970: 1_000)

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: root.appendingPathComponent("library.sqlite").path)
        recorder = ListeningSignalRecorder(fileURL: root.appendingPathComponent("signals.jsonl"), flushDelay: 60)
        try seed(store)
    }

    override func tearDownWithError() throws {
        store = nil
        try? FileManager.default.removeItem(at: root)
    }

    func testWaitingFailureAndRecordingNeverBecomeListening() {
        let collector = ListeningSignalCollector(recorder: recorder)
        for status in [PlaybackStatus.starting, .failed, .recording, .paused, .idle] {
            for second in [0, 2] {
                collector.playbackProgress(itemId: "item", status: status, repository: store, at: epoch.addingTimeInterval(Double(second)))
            }
        }
        collector.flush()
        XCTAssertTrue(recorder.signals().isEmpty)
    }

    func testStartingBetweenConfirmedIntervalsClosesAtTheLastPlayingTick() {
        let collector = ListeningSignalCollector(recorder: recorder)
        for (second, status) in [(0, PlaybackStatus.starting), (2, .starting), (10, .playing), (12, .playing),
                                 (14, .starting), (16, .starting), (30, .playing), (31, .playing), (32, .paused)] {
            collector.playbackProgress(itemId: "item", status: status, repository: store, at: epoch.addingTimeInterval(Double(second)))
        }
        collector.flush()
        let signals = recorder.signals()
        XCTAssertEqual(signals.map(\.event), [.listened(seconds: 2), .listened(seconds: 1)])
        XCTAssertEqual(signals.map(\.at), [epoch.addingTimeInterval(10), epoch.addingTimeInterval(30)])
        XCTAssertEqual(signals.map { $0.item?.id }, ["entry", "entry"])
    }

    /// A network stall leaves the session reading as playing while the player waits; that time is not listening.
    /// A brief wait between rendered sentences stays inside the interval.
    func testAStallWhileTheSessionReadsPlayingIsNotListening() {
        let collector = ListeningSignalCollector(recorder: recorder)
        let stall: [(Int, PlaybackTransportState)] = [(0, .playing), (2, .playing)]
            + stride(from: 4, through: 20, by: 2).map { ($0, .waiting) } + [(22, .playing), (24, .playing)]
        let sentenceGap: [(Int, PlaybackTransportState)] = [(100, .playing), (102, .waiting), (104, .playing), (106, .playing)]
        for (second, transport) in stall + sentenceGap {
            collector.playbackProgress(itemId: "item", status: .playing, transport: transport, repository: store,
                                       at: epoch.addingTimeInterval(Double(second)))
        }
        collector.flush()
        let signals = recorder.signals()
        XCTAssertEqual(signals.map(\.event), [.listened(seconds: 2), .listened(seconds: 2), .listened(seconds: 6)])
        XCTAssertEqual(signals.map(\.at), [0, 22, 100].map { epoch.addingTimeInterval($0) })
    }

    func testBlockedContextReadDoesNotBlockTheCallerOrReorderPause() {
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let returned = expectation(description: "playback tick returned before context read was released")
        let collector = ListeningSignalCollector(recorder: recorder, resolve: { id, repository in
            entered.signal()
            _ = release.wait(timeout: .now() + 5)
            return ListeningSignalContext.load(forItemId: id, from: repository)
        })
        let repository = store!, time = epoch
        DispatchQueue.global().async {
            collector.playbackProgress(itemId: "item", status: .playing, repository: repository, at: time)
            collector.playbackProgress(itemId: "item", status: .playing, repository: repository, at: time.addingTimeInterval(2))
            collector.endListening()
            returned.fulfill()
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        wait(for: [returned], timeout: 1)
        release.signal()
        collector.flush()
        XCTAssertEqual(recorder.signals().map(\.event), [.listened(seconds: 2)])
    }

    func testContextIsCachedForTicksAndRefreshedAfterStop() throws {
        let count = Counter()
        let collector = ListeningSignalCollector(recorder: recorder, resolve: { id, repository in
            count.increment()
            return ListeningSignalContext.load(forItemId: id, from: repository)
        })
        for second in 0...4 {
            collector.playbackProgress(itemId: "item", status: .playing, repository: store, at: epoch.addingTimeInterval(Double(second)))
        }
        collector.endListening()
        collector.flush()
        XCTAssertEqual(count.value, 1)
        var subscription = try XCTUnwrap(store.loadFeedSubscriptions().first)
        subscription.source.title = "Renamed"
        try store.saveFeedSubscription(subscription)
        for second in 10...11 {
            collector.playbackProgress(itemId: "item", status: .playing, repository: store, at: epoch.addingTimeInterval(Double(second)))
        }
        collector.endListening()
        collector.flush()
        XCTAssertEqual(count.value, 2)
        XCTAssertEqual(recorder.signals().map { $0.source.title }, ["Notes", "Renamed"])
    }

    /// #1340: the item had no followed source when playback began, so the collector cached "none".
    /// Then the item got the source link of a feed already followed, with the subscriptions untouched
    /// and no stop in between. Only the item's own fields tell the collector to look again.
    func testAnItemThatGainsAFollowedSourceMidPlaybackIsCreditedWithoutTheSubscriptionsChanging() throws {
        try store.saveItem(Item(id: "plain", title: "Plain", mediaType: "article", text: "Words",
                                externalReference: nil, status: "ready"))
        let subscriptions = try store.loadFeedSubscriptions()
        let collector = ListeningSignalCollector(recorder: recorder)
        for second in 0...2 {
            collector.playbackProgress(itemId: "plain", status: .playing, repository: store, at: epoch.addingTimeInterval(Double(second)))
        }
        collector.flush()
        XCTAssertEqual(recorder.signals().map { $0.source.id }, ["none-article"],
                       "no followed source yet, so the listening is the item's own (#5870), crediting no feed")

        var item = try store.loadItem(id: "plain")
        item.sourceURL = "https://example.com/feed"
        try store.saveItem(item)
        XCTAssertEqual(try store.loadFeedSubscriptions(), subscriptions)
        for second in 10...12 {
            collector.playbackProgress(itemId: "plain", status: .playing, repository: store, at: epoch.addingTimeInterval(Double(second)))
        }
        collector.endListening()
        collector.flush()

        XCTAssertEqual(recorder.signals().map(\.event), [.listened(seconds: 2), .listened(seconds: 2)])
        XCTAssertEqual(recorder.signals().map { $0.source.id }, ["none-article", "source"])
    }

    /// #1353: the check for #1340 read the whole item, text and document structure included, on
    /// every tick (twice a second). It now reads the item once and again only after the item was written.
    func testSteadyTicksReadTheItemOnceAndAWriteIsStillNoticed() throws {
        let repository = ItemReadCountingRepository()
        try seed(repository)
        let collector = ListeningSignalCollector(recorder: recorder)
        collector.playbackProgress(itemId: "item", status: .playing, repository: repository, at: epoch)
        collector.flush()
        let readsAfterFirstTick = repository.itemReads
        XCTAssertGreaterThan(readsAfterFirstTick, 0)

        for second in 1...20 {
            collector.playbackProgress(itemId: "item", status: .playing, repository: repository,
                                       at: epoch.addingTimeInterval(Double(second)))
        }
        collector.flush()
        XCTAssertEqual(repository.itemReads, readsAfterFirstTick, "20 steady ticks read the item again")

        var item = try repository.loadItem(id: "item")
        item.externalReference = "https://example.com/posts/2"
        try repository.saveItem(item)
        let readsBeforeChange = repository.itemReads
        for second in 21...22 {
            collector.playbackProgress(itemId: "item", status: .playing, repository: repository,
                                       at: epoch.addingTimeInterval(Double(second)))
        }
        collector.flush()
        XCTAssertGreaterThan(repository.itemReads, readsBeforeChange, "a saved item is read again")
        XCTAssertLessThanOrEqual(repository.itemReads - readsBeforeChange, 2, "and then only once for the change")
    }

    /// The same, on the real store, whose revision the app's collector watches: a tick after an item's
    /// own link changes still re-resolves it (#1340), and another item's save does not.
    func testTheStoresItemRevisionMovesOnlyWithThatItem() throws {
        let before = store.itemRevision(id: "item")
        XCTAssertEqual(store.itemRevision(id: "item"), before, "asking does not move it")
        try store.saveItem(Item(id: "other", title: "Other", mediaType: "article", text: "Words",
                                externalReference: nil, status: "ready"))
        XCTAssertEqual(store.itemRevision(id: "item"), before, "another item's save is not this item's change")
        var item = try store.loadItem(id: "item")
        XCTAssertEqual(store.itemRevision(id: "item"), before, "reading does not move it")
        item.sourceTitle = "Renamed"
        try store.saveItem(item)
        let afterSave = store.itemRevision(id: "item")
        XCTAssertNotEqual(afterSave, before)
        try store.deleteItem(id: "item")
        let afterDelete = store.itemRevision(id: "item")
        XCTAssertNotEqual(afterDelete, afterSave)
        try store.reset()
        XCTAssertNotEqual(store.itemRevision(id: "item"), afterDelete, "a reset can remove any item")
    }

    /// #1048 (PERSIST-11): the test above renames the subscription between the spells, which makes
    /// the collector re-resolve whatever stopping did. Here nothing about the follows changes, only
    /// the item's link to a feed entry, so a cache that survived the stop would keep the old entry.
    func testStoppingForgetsTheItemsContextEvenWhenTheFollowsDidNotChange() throws {
        let count = Counter()
        let collector = ListeningSignalCollector(recorder: recorder, resolve: { id, repository in
            count.increment()
            return ListeningSignalContext.load(forItemId: id, from: repository)
        })
        for second in 0...4 {
            collector.playbackProgress(itemId: "item", status: .playing, repository: store, at: epoch.addingTimeInterval(Double(second)))
        }
        collector.endListening()
        collector.flush()
        XCTAssertEqual(count.value, 1)

        try store.saveFeedEntry(FeedEntry(id: "entry-2", subscriptionId: "subscription",
            canonicalURL: "https://example.com/posts/2", title: "Two", publishedAt: epoch))
        var item = try store.loadItem(id: "item")
        item.externalReference = "https://example.com/posts/2"
        try store.saveItem(item)
        for second in 10...11 {
            collector.playbackProgress(itemId: "item", status: .playing, repository: store, at: epoch.addingTimeInterval(Double(second)))
        }
        collector.endListening()
        collector.flush()

        XCTAssertEqual(count.value, 2, "the second spell resolves the item again")
        XCTAssertEqual(recorder.signals().map { $0.item?.id }, ["entry", "entry-2"],
                       "and files its listening under the entry the item is linked to now")
    }

    func testQueuedArticleActionsAreIncludedInExplicitExportAndKeepPacketProvenance() throws {
        let collector = ListeningSignalCollector(recorder: recorder)
        collector.record(.margin(kind: .written, length: 12), itemId: "item", repository: store, at: epoch)
        collector.record(.margin(kind: .spoken, length: 4), itemId: "item", repository: store, at: epoch)
        collector.record(.export(packetId: "ours", marginCount: 2), itemId: "item", repository: store, at: epoch)
        collector.packetImport(itemId: "item", packetId: "ours", marginCount: 2, repository: store, at: epoch)
        collector.packetImport(itemId: "item", packetId: "theirs", marginCount: 1, repository: store, at: epoch)
        collector.record(.finish, itemId: "item", repository: store, at: epoch)
        collector.record(.share, itemId: "item", repository: store, at: epoch)
        collector.dismiss(entryId: "entry", repository: store, at: epoch)
        let url = try XCTUnwrap(collector.exportCopy(to: root.appendingPathComponent("export")))
        let signals = ListeningSignalRecorder.read(url)
        XCTAssertEqual(signals.map(\.event), [.margin(kind: .written, length: 12), .margin(kind: .spoken, length: 4),
            .export(packetId: "ours", marginCount: 2), .packetImport(packetId: "ours", fromOther: false, marginCount: 2),
            .packetImport(packetId: "theirs", fromOther: true, marginCount: 1), .finish, .share, .dismiss])
        XCTAssertTrue(signals.allSatisfy { $0.source.id == "source" && $0.item?.id == "entry" })
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("https://"))
    }

    /// #867: an export from an item with no followed source once logged no row, so after the listener
    /// followed that source (and the app relaunched) their own packet read as from someone else. Since
    /// #5870 the export logs an unfollowed row, and the packet id is noted beside the log as well.
    func testAnExportFromAnUnfollowedItemStillMarksItsPacketAsOurs() throws {
        let library = try SQLiteSessionStore(path: root.appendingPathComponent("unfollowed.sqlite").path)
        try library.saveItem(Item(id: "item", title: "One", mediaType: "article", text: "Words",
                                  externalReference: "https://example.com/posts/1", status: "ready"))
        let log = root.appendingPathComponent("relaunch", isDirectory: true).appendingPathComponent("signals.jsonl")

        let first = ListeningSignalCollector(recorder: ListeningSignalRecorder(fileURL: log, flushDelay: 60))
        first.record(.export(packetId: "ours", marginCount: 2), itemId: "item", repository: library, at: epoch)
        first.flush()
        XCTAssertEqual(ListeningSignalRecorder.read(log).map { $0.source.subscriptionKind }, ["none"],
                       "an item without a followed source logs an unfollowed row (#5870)")

        try library.saveFeedSubscription(FeedSubscription(id: "subscription", source: SourceIdentity(
            id: "source", kind: .articleFeed, canonicalURL: "https://example.com/feed", host: "example.com", title: "Notes")))
        try library.saveFeedEntry(FeedEntry(id: "entry", subscriptionId: "subscription",
            canonicalURL: "https://example.com/posts/1", title: "One", publishedAt: epoch))

        let relaunched = ListeningSignalCollector(recorder: ListeningSignalRecorder(fileURL: log, flushDelay: 60))
        relaunched.packetImport(itemId: "item", packetId: "ours", marginCount: 2, repository: library, at: epoch)
        relaunched.packetImport(itemId: "item", packetId: "theirs", marginCount: 1, repository: library, at: epoch)
        relaunched.flush()
        XCTAssertEqual(ListeningSignalRecorder.read(log).map(\.event), [
            .export(packetId: "ours", marginCount: 2),
            .packetImport(packetId: "ours", fromOther: false, marginCount: 2),
            .packetImport(packetId: "theirs", fromOther: true, marginCount: 1),
        ])
    }

    private func seed(_ repository: any SessionRepository) throws {
        try repository.saveFeedSubscription(FeedSubscription(id: "subscription", source: SourceIdentity(
            id: "source", kind: .articleFeed, canonicalURL: "https://example.com/feed", host: "example.com", title: "Notes")))
        try repository.saveFeedEntry(FeedEntry(id: "entry", subscriptionId: "subscription",
            canonicalURL: "https://example.com/posts/1", title: "One", publishedAt: epoch))
        try repository.saveItem(Item(id: "item", title: "One", mediaType: "article", text: "Words",
                                    externalReference: "https://example.com/posts/1", status: "ready"))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); defer { lock.unlock() }; count += 1 }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

/// Counts every whole-item read, the cost #1353 is about.
private final class ItemReadCountingRepository: InMemorySessionRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    var itemReads: Int { lock.lock(); defer { lock.unlock() }; return reads }
    override func loadItem(id: String) throws -> Item {
        lock.lock(); reads += 1; lock.unlock()
        return try super.loadItem(id: id)
    }
}
