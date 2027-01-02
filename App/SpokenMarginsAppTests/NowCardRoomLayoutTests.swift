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

    /// Test Desk on 831a5e4d, iPhone 17 at the default size: "Margin from Ada is here" cut the item's title in half. Where a
    /// card taller than the room ends on the title, none of it is drawn; it keeps its place and VoiceOver still reads it.
    func testACardOverTheTitleLeavesNoHalfOfIt() async throws {
        var cuts = 0
        var seen: [String] = []
        for (name, words) in [("Ada", "So true. I kept coming back to this part, and then to the one after it, all week."),
                              ("Benjamin Oyelaran-Whitfield", "So true."),
                              ("Benjamin Oyelaran-Whitfield", "So true. I kept coming back to this part, and then to the one after it, all week.")] {
            let model = try makePodcast(withFriend: true, name: name, words: words)
            let place = "\(name), \(words.count) letters"
            let mounted = try mount(model, size: CGSize(width: 393, height: 852), textSize: .large)
            defer { mounted.close() }
            try await showNow(mounted, place)
            let countdown = headline(mounted)
            model.pendingImportedCommentary = model.importedCommentaryPrompts(includeAnnounced: true).first
            let after = try await steady(mounted, place) { _ in self.headline(mounted) != nil && self.headline(mounted) != countdown }
            let card = PlayerSplitRoomProbe.cardDrawn
            let title = try XCTUnwrap(after["playback.title"], "\(place): the title left the page")
            seen.append("\(place): card \(card), title \(title)")
            // The card's soft edge alone covers about 6 pt under it.
            guard title.minY < card.maxY, title.maxY > card.maxY + 8 else { continue }
            cuts += 1
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.preferredRange = .standard
            let image = try XCTUnwrap(UIGraphicsImageRenderer(bounds: mounted.window.bounds, format: format).image { _ in
                _ = mounted.window.drawHierarchy(in: mounted.window.bounds, afterScreenUpdates: true)
            }.cgImage)
            // From just under the card to the title's end: one colour all through.
            let band = CGRect(x: title.minX, y: card.maxY + 2, width: title.width, height: title.maxY - card.maxY - 2)
            XCTAssertLessThan(try Self.spread(of: image, in: band), 12, "\(place): part of the title at \(title) shows under the card at \(card)")
        }
        XCTAssertGreaterThan(cuts, 0, "no card ended on the title, so this proves nothing: \(seen)")
    }

    /// The widest difference in any colour channel between two points of `rect`.
    private static func spread(of image: CGImage, in rect: CGRect) throws -> Int {
        let part = try XCTUnwrap(image.cropping(to: rect.integral))
        var data = [UInt8](repeating: 0, count: part.width * part.height * 4)
        data.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: part.width, height: part.height, bitsPerComponent: 8,
                      bytesPerRow: part.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        }
        return (0..<3).map { channel in
            let values = stride(from: channel, to: data.count, by: 4).map { Int(data[$0]) }
            return (values.max() ?? 0) - (values.min() ?? 0)
        }.max() ?? 0
    }

    /// The failure tag's place is chosen from `placeHeight` before it is drawn. A taller one would lie over a friend's card or
    /// squeeze it after the choice (audit on d484dd6, which found the height guessed at 52).
    func testEveryFeedbackTagIsAsTallAsItsPlace() throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        let origin = { (work: FeedbackOrigin.Work) in FeedbackOrigin(itemId: "item", sessionId: "session", work: work) }
        let retry = UserFeedbackEvent.Retry(key: "test", action: {})
        for (kind, work, offersRetry) in [(.error, .summary, true), (.error, .marginTranscription, true), (.warning, .marginTranscription, false)]
            as [(UserFeedbackEvent.Kind, FeedbackOrigin.Work, Bool)] {
            let event = UserFeedbackEvent(kind: kind, message: "It failed.", retry: offersRetry ? retry : nil, origin: origin(work))
            let tag = try XCTUnwrap(PlaybackFeedbackTag(
                kind: kind, origin: event.origin, offersRetry: offersRetry, playbackScreenVisible: true, playingItemId: "item",
                playingSessionId: "session"))
            // The narrowest is an iPhone SE's pane on its side, less the 60 pt the tag leaves beside a card's headline.
            for width in [260, 315, 375, 402] as [CGFloat] { for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
                let host = UIHostingController(rootView: AnyView(
                    PlaybackFeedbackTagView(event: event, tag: tag).overPage.environmentObject(model).environment(\.dynamicTypeSize, size)))
                host.safeAreaRegions = []
                let height = host.sizeThatFits(in: CGSize(width: width, height: 4_000)).height
                XCTAssertEqual(height, PlaybackFeedbackTagView.placeHeight, accuracy: 0.5, "\"\(tag.text)\", \(width) pt wide at \(size)")
            } }
        }
    }

    /// A failure tag that is already up when Now is drawn, on opening the player and on coming back from Timeline, never
    /// lies over the friend's card's buttons, nor the card over the tag's, whatever was measured first (audit on b43d780).
    func testAFeedbackTagAlreadyUpNeverCoversAFriendsCardsButtonsAtTheDefaultSize() async throws {
        try await assertATagAlreadyUpCoversNoButton(size: .large)
    }

    func testAFeedbackTagAlreadyUpNeverCoversAFriendsCardsButtonsAtTheLargestSize() async throws {
        try await assertATagAlreadyUpCoversNoButton(size: .accessibility5)
    }

    private func assertATagAlreadyUpCoversNoButton(size: DynamicTypeSize) async throws {
        for window in Self.windows {
            let model = try makePodcast(withFriend: true)
            failSummary(on: model)
            let mounted = try mount(model, size: window.size, textSize: size)
            defer { mounted.close() }
            let opened = "\(window.name), \(size), the player opening"
            try await showNow(mounted, opened)
            try await checkTag(in: mounted, place: opened)

            let back = "\(window.name), \(size), back from Timeline"
            XCTAssertTrue(mounted.activate { $0.identifier == "playback.timeline.button" }, "\(back): no Timeline button")
            _ = try await steady(mounted, back + ", on Timeline") { _ in self.headline(mounted) == nil }
            try await showNow(mounted, back)
            try await checkTag(in: mounted, place: back)

            model.pendingImportedCommentary = model.importedCommentaryPrompts(includeAnnounced: true).first
            _ = try await steady(mounted, back + ", his Margin waiting") { $0["importedCommentary.listen"] != nil }
            try await checkTag(in: mounted, place: back + ", his Margin waiting")
        }
    }

    /// The case the three phones don't hit: the friend's card fits above Next Margin's place, but not with the tag between
    /// them. The window is sized until that is so. Chosen before the card was measured, the tag's place was under the card,
    /// which then ran into it.
    func testAFeedbackTagAlreadyUpGoesOverTheHeadlineWhereTheCardLeavesItNoRoom() async throws {
        for size in [DynamicTypeSize.large, .accessibility5] {
            var height: CGFloat = 667
            var left: CGFloat = .infinity // between the countdown card's room and the tall pill's place
            for _ in 0..<6 {
                let mounted = try mount(try makePodcast(withFriend: true), size: CGSize(width: 375, height: height), textSize: size)
                defer { mounted.close() }
                try await showNow(mounted, "\(size), \(height) pt tall")
                _ = try await steady(mounted, "\(size), \(height) pt tall") { $0["marginCard"] != nil }
                left = try probe("tall top") - probe("slot top") - probe("open card's")
                if (4...20).contains(left) { break }
                height -= left - 12
            }
            XCTAssertTrue((4...20).contains(left), "\(size): no window leaves the tag too little room, so this proves nothing; \(left) pt at \(height)")

            let model = try makePodcast(withFriend: true)
            failSummary(on: model)
            let mounted = try mount(model, size: CGSize(width: 375, height: height), textSize: size)
            defer { mounted.close() }
            for place in ["\(size), the player opening", "\(size), back from Timeline"] {
                if place.hasSuffix("Timeline") {
                    XCTAssertTrue(mounted.activate { $0.identifier == "playback.timeline.button" }, "\(place): no Timeline button")
                    _ = try await steady(mounted, place + ", on Timeline") { _ in self.headline(mounted) == nil }
                }
                try await showNow(mounted, place)
                try await checkTag(in: mounted, place: place)
                let frames = try await steady(mounted, place) { $0["playback.feedbackTag.dismiss"] != nil && $0["marginCard"] != nil }
                let card = try XCTUnwrap(frames["marginCard"]), tag = try XCTUnwrap(frames["playback.feedbackTag.dismiss"])
                XCTAssertLessThan(tag.midY, card.midY, "\(place): the tag at \(tag) isn't over the headline of the card at \(card); \(PlayerSplitRoomProbe.line)")
            }
        }
    }

    /// A number from the player's own measure line, by the words before it.
    private func probe(_ name: String) throws -> CGFloat {
        let line = PlayerSplitRoomProbe.room
        let after = try XCTUnwrap(line.range(of: name + " "), "no \(name) in \(line)").upperBound
        let number = line[after...].prefix { $0.isNumber || $0 == "." || $0 == "-" }
        return CGFloat(try XCTUnwrap(Double(number), "\(name) isn't a number in \(line)"))
    }

    private func failSummary(on model: Gate1AppModel) {
        model.screen = .playback
        model.snapshot.sessionId = "tag-session"
        model.feedbackEvent = UserFeedbackEvent(
            kind: .error, message: "The summary failed.", retry: .init(key: "test", action: {}),
            origin: FeedbackOrigin(itemId: model.selectedItem.id, sessionId: "tag-session", work: .summary))
        XCTAssertNotNil(model.playbackFeedbackTag, "no tag, so this proves nothing")
    }

    private func checkTag(in mounted: MountedTree, place: String) async throws {
        let frames = try await steady(mounted, place) { $0["playback.feedbackTag.dismiss"] != nil && $0["marginCard"] != nil }
        let card = try XCTUnwrap(frames["marginCard"])
        let tag = ["playback.feedbackTag", "playback.feedbackTag.retry", "playback.feedbackTag.dismiss"].compactMap { frames[$0] }
            .reduce(CGRect.null) { $0.union($1) }
        let buttons = mounted.nodes().filter { $0.traits.contains(.button) && card.insetBy(dx: -1, dy: -1).contains($0.frame) }
            .filter { !($0.identifier ?? "").hasPrefix("playback.feedbackTag") }
        XCTAssertFalse(buttons.isEmpty, "\(place): the card at \(card) has no button, so nothing is compared with the tag")
        for button in buttons {
            let shared = button.frame.intersection(tag)
            XCTAssertTrue(shared.isNull || shared.height < 1 || shared.width < 1,
                          "\(place): the tag at \(tag) and \(button.identifier ?? button.label ?? "a button") at \(button.frame) lie over each other; card \(card); \(PlayerSplitRoomProbe.line)")
        }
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

    /// Opening the Library, coming back to the app and a new copy each ask for a clipboard check. iOS can hold a check's
    /// thread, and three at once left the app none (hosted run 52670943259), so they take turns.
    func testClipboardChecksTakeTurnsAndTheLastOneStillRuns() async throws {
        let log = CheckLog()
        let suite = "clipboard-checks-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let clipboard = ClipboardLinkOfferModel(defaults: defaults) { await log.check() }
        let first = Task { await clipboard.refresh() }
        while await log.started == 0 { await Task.yield() }
        // The Library that asked first closes while iOS is still answering.
        first.cancel()
        var asked = 0
        let others = (0..<2).map { _ in
            Task {
                asked += 1
                await clipboard.refresh()
            }
        }
        while asked < 2 { await Task.yield() }
        await log.open()
        await first.value
        for other in others { await other.value }
        let (started, most, cancelled) = await (log.started, log.most, log.cancelled)
        XCTAssertEqual(most, 1, "two clipboard checks ran at once")
        XCTAssertEqual(started, 2, "the copy that came during the first check was never looked at, or was looked at twice")
        XCTAssertFalse(cancelled, "a check was cancelled with the view that asked for another")
    }

    /// Counts clipboard checks, and holds each until it is opened.
    private actor CheckLog {
        private(set) var started = 0
        private(set) var most = 0
        private(set) var cancelled = false
        private var running = 0
        private var isOpen = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        func check() async -> ClipboardLinkOfferModel.Check {
            started += 1
            running += 1
            most = max(most, running)
            if !isOpen { await withCheckedContinuation { waiting.append($0) } }
            running -= 1
            cancelled = cancelled || Task.isCancelled
            return (0, .init(probableWebURL: false, hasURLs: false, hasStrings: false, itemCount: 0))
        }

        func open() {
            isOpen = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    // MARK: - Fixtures

    /// A paused podcast at 20:00 of an hour, with two of Ben's spoken Margins ahead or none.
    private func makePodcast(withFriend: Bool, name: String = "Ben", words: String = "So true.") throws -> Gate1AppModel {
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
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "An episode"), displayLabel: "\(name) (synthetic test)",
            importedAt: Date(), sourceResolutionStatus: .resolved, isEnabled: true, isMuted: false, revealMode: .companion)
        let records = [1_300_000, 1_900_000].enumerated().map { index, ms in
            ImportedCommentaryInterjection(
                id: "card-room-\(index)", layerId: layer.id, packageScopedId: "card-room-\(index)", createdAt: Date(),
                anchorEvidence: PortableAnchorEvidence(anchorType: .media), approvedTranscript: words,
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
