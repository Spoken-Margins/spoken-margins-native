@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #7112: nothing the listener can tap moves when a card comes, changes or goes. Each test mounts the real screen, reads
/// every watched control's frame, makes one arrival, and reads the frames again.
///
/// - An item with a friend's Margins keeps one room at the top of Now, so its countdown turning into a waiting Margin, into
///   the last-Margin card, or into nothing, moves no title, switch or dock button. On `main` before #7112 the card's own
///   height decided where the page began.
/// - An item with none keeps no room: a card floats above Next Margin's place.
/// - The Library's copied-link offer floats over the list's end, where it was the list's first row.
@MainActor
final class NowCardRoomLayoutTests: XCTestCase {
    /// A ceiling only: every wait returns as soon as its state holds.
    private static let ceiling: Duration = .seconds(30)
    private static var automationWasEnabled: Int32?

    override class func setUp() {
        super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override class func tearDown() {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        super.tearDown()
    }

    private static let windows: [(name: String, size: CGSize)] = [
        ("393 by 852", CGSize(width: 393, height: 852)),
        ("iPhone SE portrait", CGSize(width: 375, height: 667)),
        ("iPhone SE landscape", CGSize(width: 667, height: 375)),
    ]

    /// The dock and the switch: on screen in every stage.
    private static let dock = ["playback.play.button", "playback.interject.button",
                               "playback.now.button", "playback.timeline.button", "playback.margins.button"]
    /// The page's own: its title, the friend auto-play switch, and the heading of the first Nearby row.
    private static let page = ["playback.title", "importedCommentary.autoPlay", nearby]
    private static let nearby = "Nearby Margins"

    // MARK: - Now, with a friend's Margins

    func testAFriendsCardArrivingChangingOrLeavingMovesNoControlAtTheDefaultSize() async throws {
        try await assertAFriendsCardMovesNothing(size: .large)
    }

    func testAFriendsCardArrivingChangingOrLeavingMovesNoControlAtTheLargestSize() async throws {
        try await assertAFriendsCardMovesNothing(size: .accessibility5)
    }

    func testAFriendsCardArrivingChangingOrLeavingMovesNoControlAtAccessibility3() async throws {
        try await assertAFriendsCardMovesNothing(size: .accessibility3)
    }

    private func assertAFriendsCardMovesNothing(size: DynamicTypeSize) async throws {
        for window in Self.windows {
            let model = try makePodcast(withFriend: true)
            let mounted = try mount(model, size: window.size, textSize: size)
            defer { mounted.close() }
            let start = "\(window.name), \(size), the countdown"
            try await showNow(mounted, start)
            let first = try await steady(mounted, start) { $0["marginCard"] != nil && $0["playback.play.button"] != nil }
            if window.size.height > 700, size == .large {
                for id in Self.page {
                    XCTAssertNotNil(first[id], "\(start): \(id) isn't showing, so nothing is compared with it; \(PlayerSplitRoomProbe.line)")
                }
            }
            checkCard(in: mounted, frames: first, place: start, window: window.size)

            var before = first
            let onItsSide = window.size.width > window.size.height
            let stages: [(name: String, make: () -> Void)] = [
                ("his Margin waiting for a tap", {
                    model.pendingImportedCommentary = model.importedCommentaryPrompts(includeAnnounced: true).first
                }),
                ("the countdown again", { model.pendingImportedCommentary = nil }),
                ("after his last Margin", {
                    for prompt in model.importedCommentaryPrompts(includeAnnounced: true) {
                        model.sharedMarginOffers.markAnnounced(prompt.id)
                    }
                    model.snapshot.currentMediaTimeMs = 2_000_000
                }),
                ("no card", {
                    model.selectedItem.importedCommentaryLayers = []
                    model.selectedItem.importedCommentaryInterjections = [:]
                    model.sharedMarginRows = []
                }),
            ]
            for stage in stages {
                let place = "\(window.name), \(size), \(stage.name)"
                let words = headline(mounted)
                stage.make()
                let gone = stage.name == "no card"
                let after = try await steady(mounted, place) { _ in
                    gone ? self.headline(mounted) == nil : self.headline(mounted) != nil && self.headline(mounted) != words
                }
                for id in Self.dock + Self.page {
                    // Its own controls go with a friend's Margins, and the rows under it close up: his Margins left.
                    if gone, id == "importedCommentary.autoPlay" || id == Self.nearby { continue }
                    guard let old = before[id] else { continue }
                    guard let new = after[id] else {
                        // On its side at accessibility sizes a Margin about to sound hides the page (#5490).
                        if Self.page.contains(id), onItsSide, size.isAccessibilitySize { continue }
                        XCTFail("\(place): \(id) went, from \(old)")
                        continue
                    }
                    // With his Margins gone the Margins tab drops their count, and at the largest size its taller word lifts the
                    // dock by about a point. That is the tab's own text, not the card.
                    assertSame(old, new, within: gone && Self.dock.contains(id) ? 2 : 0.5, "\(place): \(id) moved from \(old) to \(new)")
                }
                if !gone { checkCard(in: mounted, frames: after, place: place, window: window.size) }
                before.merge(after) { _, new in new }
            }
        }
    }

    /// The card ends above whatever floats under it, with every one of its buttons whole (#6798): Next Margin or the tall
    /// pill, and the dock. "1 note" is in `testALinkNotesCardNeverCoversNextMarginUnderAFriendsCard`.
    private func checkCard(in mounted: MountedTree, frames: [String: CGRect], place: String, window: CGSize) {
        guard let card = frames["marginCard"] else { return XCTFail("\(place): no card") }
        // A landscape phone window drawn on another phone reports the card's frame 18 pt high (`standsForThisSimulator`).
        guard window.height > window.width else { return }
        for id in ["playback.nextMargin.pill", "playback.secondListen.pill", "playback.endShare.pill", "playback.controls"] {
            if let under = frames[id], card.maxY > under.minY + 0.5 { XCTFail("\(place): the card at \(card) runs onto \(id) at \(under)") }
        }
        for id in ["importedCommentary.listen", "importedCommentary.dismiss"] {
            guard let button = frames[id] else { continue }
            XCTAssertTrue(card.insetBy(dx: -0.5, dy: -0.5).contains(button), "\(place): \(id) at \(button) isn't whole in the card at \(card)")
            XCTAssertGreaterThanOrEqual(button.height, 43.5, "\(place): \(id) at \(button)")
        }
    }

    /// The copy as it was before, on its own: which part makes it fill its cap?
    func testTEMPORARYTheOldCopysHeight() async throws {
        let drawn = PinnedMarginCard(subject: .friend("Ben"), stage: .upNext(msRemaining: 120_000, arrival: .toneThenTap),
                                     position: "1 of 2", noun: .episode, nextPress: .seekToLeadIn(mediaTimeMs: 60_000))
        let measuring = NowCardRoom.measuringCard(names: ["Ben"], count: 2, noun: .episode, isMedia: true, arrivals: [.toneThenTap])
        for (name, card) in [("drawn's words", drawn), ("measuring words", measuring)] {
            for hidden in [false, true] { for inLayout in [false, true] {
                let what = "\(name), hidden \(hidden), in the slot layout \(inLayout)"
                let copy = ZStack {
                    PinnedMarginCardBody(card: card, detail: card.detail, isReview: false, navigationLocked: false, surround: .soft) { _ in }
                        .environment(\.pinnedCardCap, nil)
                        .environment(\.pinnedCardFold, PinnedCardFold(offersFold: false, isFolded: false) { _ in })
                }
                .opacity(hidden ? 0 : 1)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { print("OLDCOPY \(what): \($0)") }
                let root = VStack(spacing: 0) {
                    if inLayout {
                        NowCardSlotLayout(keepsRoom: true, pageShows: true, roomAbovePill: nil, cap: 300) { copy; Color.clear; Color.clear }
                    } else { copy.fixedSize(horizontal: false, vertical: true) }
                    Spacer(minLength: 0)
                }
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
                window.rootViewController = UIHostingController(rootView: root)
                window.isHidden = false
                try await Task.sleep(for: .milliseconds(500))
                window.isHidden = true
            } }
        }
    }

    func testTEMPORARYPicturesAtTheDefaultSize() async throws { try await pictures([.large]) }
    func testTEMPORARYPicturesAtTheLargestSize() async throws { try await pictures([.accessibility5]) }

    private func pictures(_ sizes: [DynamicTypeSize]) async throws {
        let windows = Self.windows + [("iPhone 17 landscape", CGSize(width: 874, height: 402))]
        for window in windows { for size in sizes {
            let model = try makePodcast(withFriend: true)
            let mounted = try mount(model, size: window.size, textSize: size)
            defer { mounted.close() }
            let name = "\(window.name) \(size)".replacingOccurrences(of: " ", with: "-")
            for tick in 0..<6 {
                try await Task.sleep(for: .milliseconds(100))
                print("DIAG \(name) opening \(tick): \(PlayerSplitRoomProbe.line)")
            }
            try await showNow(mounted, name)
            for tick in 0..<10 {
                try await Task.sleep(for: .milliseconds(150))
                print("DIAG \(name) now \(tick): \(PlayerSplitRoomProbe.line)")
            }
            func dump(_ stage: String) {
                print("DIAG \(name) \(stage) nodes: " + mounted.nodes().map { "\($0.identifier ?? "-")|\($0.label ?? "")|\($0.frame.integral)" }.joined(separator: " ## "))
                print("DIAG \(name) \(stage) probe: \(PlayerSplitRoomProbe.line)")
                let image = UIGraphicsImageRenderer(bounds: mounted.window.bounds).image { _ in
                    _ = mounted.window.drawHierarchy(in: mounted.window.bounds, afterScreenUpdates: true)
                }
                let small = UIGraphicsImageRenderer(size: mounted.window.bounds.size, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1.5; return f }())
                    .image { _ in image.draw(in: mounted.window.bounds) }
                let text = small.jpegData(compressionQuality: 0.6)?.base64EncodedString() ?? ""
                var rest = Substring(text), index = 0
                while !rest.isEmpty {
                    print("PIC \(name)_\(stage) \(index) \(rest.prefix(3000))")
                    rest = rest.dropFirst(3000)
                    index += 1
                }
            }
            dump("countdown")
            model.pendingImportedCommentary = model.importedCommentaryPrompts(includeAnnounced: true).first
            try await Task.sleep(for: .milliseconds(900))
            dump("waiting")
        } }
    }

    // MARK: - Now, with no friend's Margins

    func testACardOnAnItemWithoutAFriendsMarginsFloatsAndMovesNothing() async throws {
        let original = SpeechAskController.shared
        let suite = "NowCardRoomLayoutTests-\(UUID().uuidString)"
        defer {
            SpeechAskController.shared = original
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        for window in Self.windows { for size in [DynamicTypeSize.large, .accessibility5] {
            let place = "\(window.name), \(size), the speech ask"
            let speech = SpeechAskController(
                defaults: try XCTUnwrap(UserDefaults(suiteName: suite + place)), access: { .notDetermined }, isSuppressed: { false },
                askSystem: {})
            defer { UserDefaults.standard.removePersistentDomain(forName: suite + place) }
            SpeechAskController.shared = speech
            let model = try makePodcast(withFriend: false)
            let mounted = try mount(model, size: window.size, textSize: size)
            defer { mounted.close() }
            let before = try await steady(mounted, place + ", before") { $0["playback.play.button"] != nil && $0["playback.title"] != nil }
            XCTAssertNil(before["speechAsk.card"], "\(place): it is up already, so this proves nothing")

            speech.spokenMarginSaved(isWritten: false)
            let after = try await steady(mounted, place) { $0["speechAsk.card"] != nil }
            for id in Self.dock + ["playback.title", Self.nearby] {
                guard let old = before[id] else { continue }
                guard let new = after[id] else { XCTFail("\(place): \(id) went, from \(old)"); continue }
                assertSame(old, new, "\(place): \(id) moved from \(old) to \(new)")
            }
            let card = try XCTUnwrap(after["speechAsk.card"])
            for id in Self.dock + ["playback.nextMargin.pill"] {
                if let control = after[id] { XCTAssertFalse(card.intersects(control), "\(place): the card at \(card) covers \(id) at \(control)") }
            }
        } }
    }

    // MARK: - The Library

    /// The offer to add a copied link comes on its own when the app sees a link on the clipboard. It pushed the search box,
    /// the chips and every item down (#7112).
    func testTheCopiedLinkOfferMovesNothingInTheLibrary() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.declineCurrentTerms()
        let store = try model.requireStore()
        let ids = (0..<4).map { "card-room-\($0)" }
        for (index, id) in ids.enumerated() {
            try store.saveItem(Item(id: id, title: "Fixture article \(index + 1)", mediaType: "text", text: "One.\n\nTwo.",
                                    externalReference: nil, status: "Ready"))
        }
        try model.refreshLibraryRows(store: store)
        UIPasteboard.general.items = []
        defer { UIPasteboard.general.items = [] }
        for size in [DynamicTypeSize.large, .accessibility3] {
            let place = "the Library at \(size)"
            UIPasteboard.general.string = "No link here"
            let mounted = try mount(AnyView(
                ExperienceLibraryScreen(addSourceRoute: .constant(nil), scrollMemory: .constant(FollowingScrollMemory()),
                                        openCollection: .constant(nil)).environmentObject(model)),
                                    size: CGSize(width: 393, height: 852), textSize: size)
            defer { mounted.close() }
            let watched = ["library.search.field", "library.filter.menu", "library.row.\(ids[3])", "library.row.\(ids[0])"]
            let before = try await steady(mounted, place + ", before") { $0["library.search.field"] != nil }
            XCTAssertNil(before["library.clipboardLink.card"], "\(place): it is up already, so this proves nothing")
            XCTAssertTrue(watched.dropFirst(2).contains { before[$0] != nil }, "\(place): no item's row is showing")

            UIPasteboard.general.url = URL(string: "https://example.com/an-article")
            let after = try await steady(mounted, place) { $0["library.clipboardLink.card"] != nil || $0["library.clipboardLink.dismiss"] != nil }
            for id in watched {
                guard let old = before[id] else { continue }
                guard let new = after[id] else { XCTFail("\(place): \(id) went, from \(old)"); continue }
                assertSame(old, new, "\(place): \(id) moved from \(old) to \(new)")
            }
        }
    }

    // MARK: - Fixtures

    /// A paused podcast at 20:00 of an hour, with two of Ben's spoken Margins ahead or none.
    private func makePodcast(withFriend: Bool) throws -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("card-room-\(UUID().uuidString).sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        var item = ItemDetailState(id: "card-room-podcast", title: "An episode", text: "")
        item.isNativeAudio = true
        item.mediaDurationMs = 3_600_000
        model.selectedItem = item.includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.transcriptBackedMedia.rawValue
        snapshot.status = .paused
        snapshot.currentMediaTimeMs = 1_200_000
        snapshot.currentPlaybackDurationMs = 3_600_000
        model.snapshot = snapshot
        guard withFriend else { return model }
        let layer = ImportedCommentaryLayer(
            id: "card-room-layer", itemId: item.id, packageDigest: "digest-\(UUID().uuidString)", packageId: "package",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "An episode"), displayLabel: "Ben (synthetic test)",
            importedAt: Date(), sourceResolutionStatus: .resolved, isEnabled: true, isMuted: false, revealMode: .companion)
        let records = [1_300_000, 1_900_000].enumerated().map { index, ms in
            ImportedCommentaryInterjection(
                id: "card-room-\(index)", layerId: layer.id, packageScopedId: "card-room-\(index)", createdAt: Date(),
                anchorEvidence: PortableAnchorEvidence(anchorType: .media), approvedTranscript: "So true.",
                audioPath: "card-room-\(index).m4a", audioDurationMs: 2_000,
                resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: ms, confidence: 1))
        }
        model.selectedItem.importedCommentaryLayers = [layer]
        model.selectedItem.importedCommentaryInterjections = [layer.id: records]
        // The rows the app fills from its store, which the last-Margin card reads.
        model.sharedMarginRows = records.map { SharedMarginRow(interjection: $0, layer: layer, itemTitle: item.title) }
        return model
    }

    // MARK: - Mounting and reading

    private func mount(_ model: Gate1AppModel, size: CGSize, textSize: DynamicTypeSize) throws -> MountedTree {
        try mount(AnyView(PlaybackScreen().environmentObject(model).environmentObject(Build23SharingCoordinator(model: model))),
                  size: size, textSize: textSize)
    }

    private func mount(_ screen: AnyView, size: CGSize, textSize: DynamicTypeSize) throws -> MountedTree {
        _ = try XCTUnwrap(IPhoneStackLimit.installedMainThreadGuard, "the iPhone stack limit is not installed in the test host (#5995)")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let onItsSide = size.width > size.height
        let host = UIHostingController(rootView: AnyView(
            screen.environment(\.dynamicTypeSize, textSize).environment(\.verticalSizeClass, onItsSide ? .compact : .regular)))
        host.traitOverrides.verticalSizeClass = onItsSide ? .compact : .regular
        host.safeAreaRegions = [] // the screen itself, without this simulator's own safe areas
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    private func headline(_ mounted: MountedTree) -> String? {
        mounted.nodes().first { $0.identifier == "marginCard.headline" || $0.identifier == "pinnedCard.caughtUp" }?.label
    }

    private func frames(_ mounted: MountedTree) -> [String: CGRect] {
        Dictionary(mounted.nodes().compactMap { node in
            (node.identifier ?? (node.label == Self.nearby ? Self.nearby : nil)).map { ($0, node.frame) }
        }, uniquingKeysWith: { first, _ in first })
    }

    /// Taps the switch's Now until the card is drawn twice, 300 ms apart: the opening pane is chosen in a task after the
    /// screen appears, so one tap before it can be undone.
    private func showNow(_ mounted: MountedTree, _ place: String) async throws {
        _ = try await mounted.waitForNode("the switch in \(place)") { $0.identifier == "playback.now.button" }
        let deadline = ContinuousClock.now + Self.ceiling
        var seen = 0
        while seen < 2, ContinuousClock.now < deadline {
            seen = headline(mounted) != nil ? seen + 1 : 0
            if seen == 0 { _ = mounted.activate { $0.identifier == "playback.now.button" } }
            try await Task.sleep(for: .milliseconds(300))
        }
        XCTAssertEqual(seen, 2, "\(place): no card on Now")
    }

    /// The frames once `ready` holds and they are the same on five looks running.
    private func steady(_ mounted: MountedTree, _ place: String, until ready: ([String: CGRect]) -> Bool) async throws -> [String: CGRect] {
        let deadline = ContinuousClock.now + Self.ceiling
        var last: [String: CGRect] = [:]
        var same = 0
        while ContinuousClock.now < deadline {
            let now = frames(mounted)
            same = ready(now) && now == last ? same + 1 : 0
            if same >= 4 { return now }
            last = now
            try await Task.sleep(for: .milliseconds(60))
        }
        return try XCTUnwrap(nil, "\(place): never came to rest in that state")
    }

    private func assertSame(_ old: CGRect, _ new: CGRect, within tolerance: CGFloat = 0.5, _ message: String) {
        for (a, b) in [(old.minX, new.minX), (old.minY, new.minY), (old.width, new.width), (old.height, new.height)]
        where abs(a - b) > tolerance { return XCTFail(message) }
    }
}
