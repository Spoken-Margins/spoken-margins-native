import Combine
import XCTest
@testable import SessionKit
@testable import SpokenMarginsApp

/// #5626: a page shared from Safari before the app's first launch is offered on the pick ("You sent this") instead of
/// an "Added … to Library." banner over it. Fails on the code before #5626, which had no arrival and posted the banner.
@MainActor
final class FirstLaunchSafariShareTests: XCTestCase {
    private static let payloadID = "browser-text-first-launch-5626"
    private static let itemID = "item-first-launch-5626"
    private var messages: [String] = []
    private var watch: AnyCancellable?

    private func freshDefaults() throws -> UserDefaults {
        let name = "FirstLaunchSafariShareTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        return try XCTUnwrap(UserDefaults(suiteName: name))
    }

    private func temporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "first-launch-share-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    /// The share extension's handoff for one article, written before the app ever ran.
    private func writeSharedPage(in directory: URL) throws {
        let payloads = directory.appending(path: "BrowserTextHandoffs")
        try FileManager.default.createDirectory(at: payloads, withIntermediateDirectories: true)
        let payload: [String: Any] = [
            "id": Self.payloadID,
            "itemId": Self.itemID,
            "schemaVersion": "browser-text-handoff.v1",
            "captureMode": "readable_page",
            "contentFormat": "markdown",
            "source": ["url": "https://www.tidewater-review.example/slow", "title": "The Case for Reading Slowly"],
            "text": String(repeating: "Reading slowly lets a sentence land before the next one starts. ", count: 40),
            "requestedContinuation": ["startSession": false, "preferredPlaybackOwner": "app"],
            "createdAt": "2026-12-11T00:00:00Z"
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        try data.write(to: payloads.appending(path: "\(Self.payloadID).json"))
    }

    /// A fresh install: the model, the guide, the drawer and the arrival as `SpokenMarginsApp` wires them.
    /// `probes`: the arrival looks in the handoff folders at launch, as `SpokenMarginsApp` makes it do (#6147).
    /// `shared`: a page waits in them.
    private func launch(defaults: UserDefaults, pickSeen: Bool = false, libraryWasEmpty: Bool = true,
                        probes: Bool = false, shared: Bool = true)
        throws -> (Gate1AppModel, FirstRunGuideModel, CatalogDrawerModel, FirstRunArrivalFeed)
    {
        let directory = temporaryDirectory()
        if shared { try writeSharedPage(in: directory) }
        let model = Gate1AppModel(
            sourceLinkHandoffStore: SourceLinkHandoffStore(baseDirectory: directory),
            browserTextHandoffStore: Gate5BrowserTextHandoffStore(baseDirectory: directory),
            audioPlaybackClient: NoopAudioPlaybackClient()
        )
        model.resetAndSeed() // the Welcome sample, seeded before the drain as at launch
        model.libraryWasEmptyAtLaunch = libraryWasEmpty
        if pickSeen { defaults.set(true, forKey: FirstRunGuideModel.pickSeenKey) }
        let guide = FirstRunGuideModel(defaults: defaults)
        let probe = probes ? FirstRunArrivalFeed.handoffFolders(
            sourceLinks: { SourceLinkHandoffStore(baseDirectory: directory) },
            browserText: { Gate5BrowserTextHandoffStore(baseDirectory: directory) }) : nil
        // The ceiling is far off, so only the probe's own answer can end the hold.
        let arrival = FirstRunArrivalFeed(defaults: defaults, pickSeen: guide.pickSeen, probe: probe, probeCeiling: .seconds(600))
        guide.arrival = arrival
        model.firstRunArrivalSink = arrival
        let drawer = try makeDrawer(defaults: defaults, guide: guide)
        watch = model.$feedbackEvent.compactMap { $0?.message }.sink { [unowned self] in self.messages.append($0) }
        return (model, guide, drawer, arrival)
    }

    private func makeDrawer(defaults: UserDefaults, guide: FirstRunGuideModel) throws -> CatalogDrawerModel {
        let bundled = try XCTUnwrap(Bundle.main.url(forResource: "catalog", withExtension: "json"))
        let cache = temporaryDirectory()
        let store = SourceCatalogStore(bundledCatalogURL: bundled, cacheDirectory: cache) { _, _ in
            throw URLError(.notConnectedToInternet)
        }
        return CatalogDrawerModel(
            store: store,
            defaults: defaults,
            subscriptions: { [] },
            follow: { _ in "source" },
            packetOpenFailures: PacketOpenFailurePresenter(),
            packs: CatalogDrawerPackActions(
                followQuietly: { _ in "quiet" }, refreshAfterBatch: {}, notForMe: { .empty }, currentNotForMe: { .empty },
                hiddenSources: { [] }, hide: { _, _ in }, showAgain: { _ in }, unfollow: { _, _ in true }
            ),
            guide: guide,
            guidedListen: { _ in true }
        )
    }

    /// Waits on state, with a ceiling (docs/testing.md, "Waiting in tests").
    private func pollUntil(_ what: String, _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(20)
        while !condition() && Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "never: \(what)", file: file, line: line)
    }

    private func drain(_ model: Gate1AppModel) async {
        model.importPendingSourceLinkHandoffs()
        await pollUntil("the shared page imported") {
            model.libraryItems.contains { $0.id == Self.itemID } && !model.isImportingPendingSourceLinkHandoffs
        }
    }

    private var addedBanners: [String] { messages.filter { $0.contains("Added") || $0.contains("Library") } }

    func testAPageSharedBeforeTheFirstLaunchIsOfferedOnThePick() async throws {
        let defaults = try freshDefaults()
        let (model, guide, drawer, arrival) = try launch(defaults: defaults)
        drawer.noteLaunch(of: model)
        await drain(model)
        drawer.settleFirstRun(at: .library)

        XCTAssertTrue(guide.showsPick)
        let shown = try XCTUnwrap(arrival.shown(accessibilitySize: false), "the pick shows no arrival")
        XCTAssertEqual(shown.hero.itemId, Self.itemID)
        XCTAssertEqual(shown.hero.state, .ready)
        XCTAssertEqual(shown.heading, "You sent this")
        XCTAssertEqual(addedBanners, [], "a banner drew over the pick")

        // Skip: the guide is over and the page is in the Library, with no banner about what the card already said.
        guide.skip()
        XCTAssertNil(arrival.shown(accessibilitySize: false))
        XCTAssertEqual(addedBanners, [])
        XCTAssertNil(defaults.stringArray(forKey: FirstRunArrivalFeed.heldItemIdsKey))
    }

    /// #6147: the pick came up before the drain had listed the page, so its question and tiles drew for a moment and
    /// "You sent this" replaced them. The launch's look in the handoff folders makes the first frame the card. Fails on
    /// the code before #6147, where the arrival was empty until the drain listed.
    func testThePicksFirstFrameIsTheArrivalWhenTheDrainHasNotListedYet() async throws {
        let (model, guide, drawer, arrival) = try launch(defaults: try freshDefaults(), probes: true)
        XCTAssertTrue(arrival.holdsPick, "the pick could draw before the launch looked for a shared page")
        await pollUntil("the launch looked in the handoff folders") { !arrival.holdsPick }
        drawer.noteLaunch(of: model)
        drawer.settleFirstRun(at: .library) // the pick comes up before any drain has run
        XCTAssertTrue(guide.showsPick)
        let first = try XCTUnwrap(arrival.shown(accessibilitySize: false), "the pick drew its question first")
        XCTAssertEqual(first.heading, "You sent this")
        XCTAssertEqual(first.hero.id, "text:" + Self.payloadID)
        XCTAssertEqual(first.hero.state, .loading)

        await drain(model)
        let ready = try XCTUnwrap(arrival.shown(accessibilitySize: false))
        XCTAssertEqual(ready.hero.itemId, Self.itemID, "the drain's outcome is the same card")
        XCTAssertEqual(ready.hero.state, .ready)
        XCTAssertEqual(ready.heading, "You sent this", "the probe's card and the drain's are one card")
        XCTAssertEqual(addedBanners, [])
    }

    /// #6147 Done when 2: with nothing shared the look finds nothing, and the plain pick shows.
    func testWithNothingSharedThePlainPickShows() async throws {
        let (model, guide, drawer, arrival) = try launch(defaults: try freshDefaults(), probes: true, shared: false)
        await pollUntil("the launch looked in the handoff folders") { !arrival.holdsPick }
        drawer.noteLaunch(of: model)
        drawer.settleFirstRun(at: .library)
        XCTAssertTrue(guide.showsPick)
        XCTAssertNil(arrival.shown(accessibilitySize: false))
        XCTAssertFalse(arrival.holdsPick)
    }

    /// A look that never answers holds the pick only until its ceiling; a listener who saw the pick is never held.
    func testTheLookHoldsThePickOnlyUntilItsCeiling() async throws {
        let stuck = FirstRunArrivalFeed(defaults: try freshDefaults(), pickSeen: false, coachIsOpen: { false },
                                        probe: {
                                            try? await Task.sleep(for: .seconds(600)) // a look that doesn't answer
                                            return (ids: [], fileDates: [:])
                                        }, probeCeiling: .milliseconds(50))
        XCTAssertTrue(stuck.holdsPick)
        await pollUntil("the ceiling let the pick draw") { !stuck.holdsPick }
        XCTAssertNil(stuck.shown(accessibilitySize: false))

        let seen = FirstRunArrivalFeed(defaults: try freshDefaults(), pickSeen: true, coachIsOpen: { false },
                                       probe: { (ids: ["text:x"], fileDates: [:]) })
        XCTAssertFalse(seen.holdsPick)
    }

    /// A handoff the look found that no drain pass gives an outcome (it stays for a later drain) doesn't keep the card
    /// loading: the next pass's end drops it, as it drops its own listed ids.
    func testAFoundHandoffWithNoOutcomeIsDroppedAtThePassEnd() async throws {
        let arrival = FirstRunArrivalFeed(defaults: try freshDefaults(), pickSeen: false, coachIsOpen: { false },
                                          probe: { (ids: ["text:gone"], fileDates: [:]) }, probeCeiling: .seconds(600))
        await pollUntil("the look answered") { !arrival.holdsPick }
        arrival.decideLaunch(pickOwed: true, existingItemIds: []) { _ in }
        XCTAssertEqual(arrival.shown(accessibilitySize: false)?.hero.state, .loading)
        arrival.arrivalEndPass(listed: [], settled: [])
        XCTAssertNil(arrival.shown(accessibilitySize: false))
    }

    /// A look that answers after a drain pass ended adds nothing: the drain already listed the folders and said what
    /// came of each, so a card it settled or dropped never comes back Loading.
    func testALookThatAnswersAfterADrainPassAddsNothing() async throws {
        let arrival = FirstRunArrivalFeed(defaults: try freshDefaults(), pickSeen: false, coachIsOpen: { false },
                                          probe: {
                                              try? await Task.sleep(for: .milliseconds(200))
                                              return (ids: ["text:dropped"], fileDates: [:])
                                          }, probeCeiling: .seconds(600))
        arrival.arrivalListed(["text:dropped"], fileDates: [:])
        arrival.arrivalEndPass(listed: ["text:dropped"], settled: []) // no outcome: dropped
        await pollUntil("the look answered") { !arrival.holdsPick }
        arrival.decideLaunch(pickOwed: true, existingItemIds: []) { _ in }
        XCTAssertNil(arrival.shown(accessibilitySize: false), "the look brought back a card the drain dropped")
    }

    /// The race the provisional claim exists for: the drain finishes before the Library read decides the pick is owed.
    func testADrainThatFinishesBeforeTheLaunchIsDecidedStillShowsTheArrival() async throws {
        let (model, guide, drawer, arrival) = try launch(defaults: try freshDefaults())
        await drain(model)
        XCTAssertEqual(addedBanners, [], "the banner posted before the launch was decided")
        drawer.noteLaunch(of: model)
        drawer.settleFirstRun(at: .library)
        XCTAssertTrue(guide.showsPick)
        XCTAssertEqual(arrival.shown(accessibilitySize: false)?.hero.itemId, Self.itemID)
        XCTAssertEqual(addedBanners, [])
    }

    /// J11 step 5 (#5837): the coach's practice share, made from the article sheet on the pick, is the coach's to
    /// confirm. Fed to the arrival, the card appeared and its `onArrive` closed the sheet, and the coach with it.
    func testACoachsPracticeShareOnThePickStaysWithTheCoach() async throws {
        let (model, guide, drawer, arrival) = try launch(defaults: try freshDefaults())
        drawer.noteLaunch(of: model)
        drawer.settleFirstRun(at: .library)
        XCTAssertTrue(guide.showsPick)
        guide.openSheet = .article
        let watch = ShareSetupWatch.shared
        let arrivedBefore = watch.arrivedItemIds.count
        watch.coachAppeared()
        defer { watch.coachDisappeared() }

        await drain(model)

        // A card would fire FirstRunArrivalSlot's onArrive, which closes the article sheet and the coach on it.
        XCTAssertNil(arrival.shown(accessibilitySize: false), "the card took over from the coach")
        XCTAssertEqual(guide.openSheet, .article)
        XCTAssertEqual(Array(watch.arrivedItemIds.dropFirst(arrivedBefore)), [Self.itemID], "the coach never heard of the page")
        XCTAssertEqual(addedBanners, [], "a banner drew over the coach")
    }

    /// A Safari toolbar share waits for the launch to decide whether the pick is owed before it picks its path: on a
    /// later launch it opens and plays its page as before, instead of joining a claim that turns out not to be owed.
    func testAToolbarShareWaitsForTheLaunchDecision() async throws {
        let arrival = FirstRunArrivalFeed(defaults: try freshDefaults(), pickSeen: false, coachIsOpen: { false })
        let decided = DecidedFlag()
        let waiter = Task { @MainActor in
            await arrival.launchDecided(ceiling: .seconds(60))
            decided.value = true
        }
        await Task.yield()
        XCTAssertFalse(decided.value, "the share went on before the launch was decided")
        arrival.decideLaunch(pickOwed: false, existingItemIds: []) { _ in }
        await waiter.value
        XCTAssertTrue(decided.value)
        XCTAssertFalse(arrival.isClaiming, "a launch that owes no pick still claimed the share")
        // Decided already: no wait at all.
        await arrival.launchDecided(ceiling: .seconds(60))
    }

    func testAListenerWhoSawThePickGetsTodaysBannerAndNoArrival() async throws {
        let (model, _, drawer, arrival) = try launch(defaults: try freshDefaults(), pickSeen: true)
        drawer.noteLaunch(of: model)
        await drain(model)
        XCTAssertNil(arrival.shown(accessibilitySize: false))
        await pollUntil("the Added banner") { !self.addedBanners.isEmpty }
    }

    /// A kill before a choice: the next launch owes no pick, and says once that the page came.
    func testHeldItemsFromAKilledFirstLaunchGetOneBannerNextLaunch() async throws {
        let defaults = try freshDefaults()
        defaults.set([Self.itemID, "item-deleted-since"], forKey: FirstRunArrivalFeed.heldItemIdsKey)
        // The drawer holds the guide weakly, as the app's own StateObject keeps it: the test keeps it too.
        let (model, guide, drawer, arrival) = try launch(defaults: defaults, libraryWasEmpty: false)
        defer { withExtendedLifetime(guide) {} }
        // The earlier launch imported the page; this one finds it in the Library and its id kept.
        model.firstRunArrivalSink = nil
        await drain(model)
        model.firstRunArrivalSink = arrival
        // The drain's import bootstraps the Library, which sets this flag from its own read: this launch's Library
        // already held the page.
        model.libraryWasEmptyAtLaunch = false
        messages = []
        drawer.noteLaunch(of: model)
        XCTAssertEqual(addedBanners.count, 1, "messages: \(messages)")
        XCTAssertNil(defaults.stringArray(forKey: FirstRunArrivalFeed.heldItemIdsKey))
    }
}

@MainActor
private final class DecidedFlag {
    var value = false
}
