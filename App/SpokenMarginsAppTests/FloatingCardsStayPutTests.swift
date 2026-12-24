@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #6512, audit on a3656c9: the cards that float over the Now pane's bottom move nothing under the listener's finger, and
/// stay inside the pane. Each test mounts the real playback screen with a friend's Margin card absent and present:
/// 1. The title, the auto-play switch and the first Nearby Margins row hold their place as the card comes and goes.
/// 2. Scrolled to the page's end, the card leaving on its own (the Margin ends) moves no Nearby Margins row. The page's
///    end room followed the card's live height, so the page got shorter and the scroll view pulled every row down.
/// 3. In a short window at accessibility5 the card starts inside the pane, under no bar, and its Listen and Dismiss are
///    whole above the dock. The dock left the pane 116 pt while the stack's floor and its lift above Next Margin are
///    220 pt.
/// 4. On an article scrolled away from the playing sentence, the card stands above Back to playing and never on it, and
///    stays there when following resumes and Back to playing goes (audit on 3a07e6b).
/// 5. In every window shape Listen and Dismiss are whole inside the part of the stack in view, and the stack is no taller
///    than its cards. On 53db996 the stack cut Dismiss off on an iPhone 17 at accessibility3 over Back to playing and at
///    accessibility5 without it, and drew 46 pt of empty band over the title in landscape. The accessibility frames of a
///    button in a scroll view run on past its edge, so the other tests passed.
/// The footnote card, the speech ask and the "what changed" card float in the same slot; the follow card, the feedback
/// tag and the Library's copied-link card share the end room and the stack's cap (`FloatingEndRoomProbeTests`).
@MainActor
final class FloatingCardsStayPutTests: XCTestCase {
    private static var automationWasEnabled: Int32?

    override class func setUp() {
        super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override class func tearDown() {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        super.tearDown()
    }

    private static let iPhone17 = CGSize(width: 402, height: 874)
    private static let rowPrefix = "playback.now.margin."

    // MARK: - 1. The card coming and going

    func testAFriendsCardComingAndGoingMovesNoControlOnNow() async throws {
        for size in [DynamicTypeSize.large, .accessibility3] {
            let place = "iPhone 17 upright, \(size)"
            let model = makePodcastModelWithNearbyMargins(count: 3)
            let mounted = try mount(model, size: Self.iPhone17, textSize: size)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            _ = try await tree.waitForNode("the auto-play switch, \(place)") { $0.identifier == "importedCommentary.autoPlay" }
            let firstRow = try await tree.waitForNode("a Nearby Margins row, \(place)") {
                $0.identifier?.hasPrefix(Self.rowPrefix) == true
            }
            let rowId = try XCTUnwrap(firstRow.identifier)
            let ids = ["playback.title", "importedCommentary.autoPlay", rowId]
            let before = try await steadyFrames(of: ids, in: tree, place: place)

            model.pendingImportedCommentary = friendsPrompt(model)
            _ = try await tree.waitForNode("the friend's card, \(place)") { $0.identifier == "marginCard" }
            let withCard = try await steadyFrames(of: ids + ["marginCard"], in: tree, place: place)
            assertSamePlace(before, withCard, "when a friend's card came", place)

            model.pendingImportedCommentary = nil
            try await pollUntil(timeout: .seconds(10)) { !tree.nodes().contains { $0.identifier == "marginCard" } }
            let after = try await steadyFrames(of: ids, in: tree, place: place)
            assertSamePlace(before, after, "when the friend's card left", place)
        }
    }

    // MARK: - 2. The card leaving with the page at its end

    func testAFriendsCardLeavingOnItsOwnMovesNoRowWhenNowIsScrolledToItsEnd() async throws {
        for size in [DynamicTypeSize.large, .accessibility3] {
            let place = "iPhone 17 upright, \(size), scrolled to the end"
            let model = makePodcastModelWithNearbyMargins(count: 12)
            model.pendingImportedCommentary = friendsPrompt(model)
            let mounted = try mount(model, size: Self.iPhone17, textSize: size)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            let title = try await tree.waitForNode("the title, \(place)") { $0.identifier == "playback.title" }
            _ = try await tree.waitForNode("the friend's card, \(place)") { $0.identifier == "marginCard" }
            let card = try await steadyFrames(of: ["marginCard"], in: tree, place: place)["marginCard"]
            let scroll = try XCTUnwrap(Self.scrollView(containing: CGPoint(x: title.frame.midX, y: title.frame.midY),
                                                       in: mounted.window), "Now's scroll view, \(place)")
            let end = max(scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height,
                          -scroll.adjustedContentInset.top)
            XCTAssertGreaterThan(end, 0, "\(place): the page must scroll, or this proves nothing")
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: end), animated: false)
            mounted.window.layoutIfNeeded()

            let rows = try await steadyRowFrames(in: tree, window: mounted.window.bounds, place: place)
            XCTAssertFalse(rows.isEmpty, "\(place): no Nearby Margins row on screen at the page's end")
            print("Floating end: \(place): card \(card.map { "\($0)" } ?? "?"), offset \(end), rows \(rows.count)")

            model.pendingImportedCommentary = nil
            try await pollUntil(timeout: .seconds(10)) { !tree.nodes().contains { $0.identifier == "marginCard" } }
            let after = try await steadyFrames(of: Array(rows.keys), in: tree, place: place)
            assertSamePlace(rows, after, "when the friend's card left on its own", place)
        }
    }

    // MARK: - 3. A short window

    func testInAShortWindowAtAccessibility5TheFriendsCardStaysInsideThePaneAboveTheDock() async throws {
        let windows: [(name: String, size: CGSize)] = [
            ("iPhone SE upright", CGSize(width: 375, height: 667)), ("a short upright window", CGSize(width: 375, height: 560)),
        ]
        for window in windows {
            let place = "\(window.name), accessibility5"
            let model = makePodcastModelWithNearbyMargins(count: 3)
            model.pendingImportedCommentary = friendsPrompt(model)
            let mounted = try mount(model, size: window.size, textSize: .accessibility5)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            _ = try await tree.waitForNode("the friend's card, \(place)") { $0.identifier == "marginCard" }
            var problems: [String] = []
            var seen = ""
            let pollDeadline = ContinuousClock.now + .seconds(10)
            repeat {
                let nodes = tree.nodes()
                let paneTop = Self.navigationBarBottom(in: mounted.window)
                problems = []
                guard let card = nodes.first(where: { $0.identifier == "marginCard" })?.frame,
                      let dock = nodes.first(where: { $0.identifier == "playback.controls" })?.frame else {
                    problems = ["the card or the dock is not in the accessibility tree"]
                    try await Task.sleep(for: .milliseconds(50))
                    continue
                }
                seen = "card \(card), dock \(dock), pane top \(paneTop)"
                if card.minY < paneTop - 0.5 {
                    problems.append("the card starts at y \(card.minY), \(paneTop - card.minY) pt above the pane's top at \(paneTop)")
                }
                if card.maxY > dock.minY + 0.5 {
                    problems.append("the card ends at y \(card.maxY), under the dock's top at \(dock.minY)")
                }
                for id in ["importedCommentary.listen", "importedCommentary.dismiss"] {
                    guard let button = nodes.first(where: { $0.identifier == id && card.insetBy(dx: -1, dy: -1).intersects($0.frame) })?.frame else {
                        problems.append("\(id) is not in the card")
                        continue
                    }
                    if button.minY < paneTop - 0.5 || button.maxY > dock.minY + 0.5 {
                        problems.append("\(id) at \(button) is not whole between the pane's top at \(paneTop) and the dock at \(dock.minY)")
                    }
                }
                if problems.isEmpty { break }
                try await Task.sleep(for: .milliseconds(50))
            } while ContinuousClock.now < pollDeadline
            print("Floating short window: \(place): \(seen)")
            for problem in problems { XCTFail("\(place): \(problem)") }
        }
    }

    // MARK: - 4. Back to playing's band

    func testOnAnArticleTheFriendsCardStandsClearOfBackToPlayingAndHoldsWhenItGoes() async throws {
        for size in [DynamicTypeSize.large, .accessibility3] {
            let place = "an article, iPhone 17 upright, \(size)"
            let model = makeArticleModel()
            let scene = NowSceneController()
            let mounted = try mount(model, size: Self.iPhone17, textSize: size, scene: scene)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            let back = "playback.now.passage.back"
            try await pollUntil(timeout: .seconds(20)) { scene.state?.playingSentenceID != nil }
            model.pendingImportedCommentary = friendsPrompt(model)
            _ = try await tree.waitForNode("the friend's card, \(place)") { $0.identifier == "marginCard" }

            // The listener scrolls away. A follow scroll coming to rest turns following back on, so say it until it holds.
            var steady = 0
            try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
                if scene.state?.offersBackToPlaying != true { scene.listenerScrolled() }
                steady = tree.nodes().contains { $0.identifier == back } ? steady + 1 : 0
                return steady >= 5
            }
            let shown = try await steadyFrames(of: ["marginCard", back, "playback.controls"], in: tree, place: place)
            let card = try XCTUnwrap(shown["marginCard"]), button = try XCTUnwrap(shown[back])
            let dock = try XCTUnwrap(shown["playback.controls"])
            print("Floating over the band: \(place): card \(card), Back to playing \(button), dock \(dock)")
            XCTAssertLessThanOrEqual(card.maxY, button.minY + 0.5,
                                     "\(place): the card \(card) covers Back to playing \(button)")
            XCTAssertLessThanOrEqual(button.maxY, dock.minY + 0.5, "\(place): Back to playing \(button) is under the dock \(dock)")

            scene.backToPlaying()
            try await pollUntil(timeout: .seconds(20)) { !tree.nodes().contains { $0.identifier == back } }
            let after = try await steadyFrames(of: ["marginCard"], in: tree, place: place)
            XCTAssertEqual(try XCTUnwrap(after["marginCard"]).maxY, card.maxY, accuracy: 0.5,
                           "\(place): the card moved when Back to playing went")
        }
    }

    // MARK: - 5. Every button inside the part of the stack in view

    func testUprightTheFriendsCardsButtonsAreWholeInTheStacksVisiblePart() async throws {
        for (name, size) in [("iPhone 17", Self.iPhone17), ("iPhone SE", CGSize(width: 375, height: 667))] {
            for textSize in [DynamicTypeSize.large, .accessibility3, .accessibility5] {
                try await checkButtonsInView("\(name) upright, \(textSize)", size: size, textSize: textSize, article: false)
            }
        }
        try await checkButtonsInView("a short upright window, accessibility5", size: CGSize(width: 375, height: 560),
                                     textSize: .accessibility5, article: false)
    }

    func testOnItsSideTheFriendsCardsButtonsAreWholeInTheStacksVisiblePart() async throws {
        for (name, size) in [("iPhone 17", CGSize(width: 874, height: 402)), ("iPhone SE", CGSize(width: 667, height: 375))] {
            for textSize in [DynamicTypeSize.large, .accessibility3, .accessibility5] {
                try await checkButtonsInView("\(name) on its side, \(textSize)", size: size, textSize: textSize, article: false)
            }
        }
    }

    func testOverBackToPlayingTheFriendsCardsButtonsAreWholeInTheStacksVisiblePart() async throws {
        for (name, size) in [("iPhone 17", Self.iPhone17), ("iPhone SE", CGSize(width: 375, height: 667)),
                             ("iPhone 17 on its side", CGSize(width: 874, height: 402))] {
            for textSize in [DynamicTypeSize.accessibility3, .accessibility5] {
                try await checkButtonsInView("an article, \(name), \(textSize)", size: size, textSize: textSize, article: true)
            }
        }
    }

    private func checkButtonsInView(_ place: String, size: CGSize, textSize: DynamicTypeSize, article: Bool) async throws {
        let model = article ? makeArticleModel() : makePodcastModelWithNearbyMargins(count: 3)
        let scene = NowSceneController()
        let stackFrame = StackFrame()
        let mounted = try mount(model, size: size, textSize: textSize, scene: scene, stack: stackFrame)
        defer { mounted.close() }
        let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
        if article { try await pollUntil(timeout: .seconds(20)) { scene.state?.playingSentenceID != nil } }
        model.pendingImportedCommentary = friendsPrompt(model)
        _ = try await tree.waitForNode("the friend's card, \(place)") { $0.identifier == "marginCard" }
        if article {
            var steady = 0
            try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
                if scene.state?.offersBackToPlaying != true { scene.listenerScrolled() }
                steady = tree.nodes().contains { $0.identifier == "playback.now.passage.back" } ? steady + 1 : 0
                return steady >= 5
            }
        }
        let ids = ["marginCard", "importedCommentary.listen", "importedCommentary.dismiss"]
        let frames = try await steadyFrames(of: ids, in: tree, place: place)
        let stack = try XCTUnwrap(stackFrame.rect, "\(place): the stack was never laid out")
        let card = try XCTUnwrap(frames[ids[0]])
        print("Floating in view: \(place): stack \(stack), card \(card)")
        for id in ids.dropFirst() {
            let button = try XCTUnwrap(frames[id])
            XCTAssertTrue(stack.insetBy(dx: -0.5, dy: -0.5).contains(button),
                          "\(place): \(id) at \(button) is cut off by the stack's visible part \(stack)")
        }
        // The card sits 8 pt inside its own background, above and below.
        XCTAssertLessThanOrEqual(stack.height, card.height + 16 + 1.5, "\(place): the stack \(stack) is taller than its card \(card)")
    }

    // MARK: - Reading frames

    private struct ControlMissing: Error {}

    /// The floating stack's frame as SwiftUI laid it out: its accessibility frame was the whole window (837fc3f68).
    private final class StackFrame { var rect: CGRect? }

    private func assertSamePlace(_ before: [String: CGRect], _ after: [String: CGRect], _ when: String, _ place: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        for (id, frame) in before.sorted(by: { $0.key < $1.key }) where id != "marginCard" {
            guard let moved = after[id] else {
                XCTFail("\(place): \(id) went away \(when)", file: file, line: line)
                continue
            }
            XCTAssertEqual(frame.minY, moved.minY, accuracy: 0.5,
                           "\(place): \(id) moved from y \(frame.minY) to \(moved.minY) \(when)", file: file, line: line)
        }
    }

    /// The controls' frames once they hold still for three polls.
    private func steadyFrames(of ids: [String], in tree: MountedTree, place: String) async throws -> [String: CGRect] {
        var last: [String: CGRect] = [:]
        var steady = 0
        try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
            let nodes = tree.nodes()
            var found: [String: CGRect] = [:]
            for id in ids {
                if let frame = nodes.first(where: { $0.identifier == id })?.frame { found[id] = frame }
            }
            guard found.count == ids.count else { steady = 0; last = [:]; return false }
            steady = found == last ? steady + 1 : 0
            last = found
            return steady >= 3
        }
        guard last.count == ids.count else {
            XCTFail("\(place): never found all of \(ids) holding still")
            throw ControlMissing()
        }
        return last
    }

    /// Every Nearby Margins row on screen, once they hold still.
    private func steadyRowFrames(in tree: MountedTree, window: CGRect, place: String) async throws -> [String: CGRect] {
        var last: [String: CGRect] = [:]
        var steady = 0
        try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
            var found: [String: CGRect] = [:]
            for node in tree.nodes() {
                // Any part on screen: above a card at accessibility3 no row fits whole, and a part shows a move as well.
                guard let id = node.identifier, id.hasPrefix(Self.rowPrefix), window.intersects(node.frame) else { continue }
                found[id] = node.frame
            }
            guard !found.isEmpty else { steady = 0; last = [:]; return false }
            steady = found == last ? steady + 1 : 0
            last = found
            return steady >= 3
        }
        return last
    }

    /// The largest scroll view under `point`: Now's page, not the dock's rows or the floating cards.
    private static func scrollView(containing point: CGPoint, in window: UIWindow) -> UIScrollView? {
        var best: UIScrollView?
        var stack: [UIView] = [window]
        while let view = stack.popLast() {
            if let scroll = view as? UIScrollView, !scroll.isHidden {
                let frame = scroll.convert(scroll.bounds, to: window)
                if frame.contains(point), frame.height > (best.map { $0.bounds.height } ?? 0) { best = scroll }
            }
            stack.append(contentsOf: view.subviews)
        }
        return best
    }

    /// The bottom of the playback screen's navigation bar in window points, or 0 when it has none.
    private static func navigationBarBottom(in window: UIWindow) -> CGFloat {
        func find(_ view: UIView) -> UINavigationBar? {
            if let bar = view as? UINavigationBar, !bar.isHidden { return bar }
            for sub in view.subviews { if let bar = find(sub) { return bar } }
            return nil
        }
        guard let bar = find(window) else { return 0 }
        return bar.convert(bar.bounds, to: window).maxY
    }

    // MARK: - Models

    /// A podcast paused at 20:00 with `count` of a friend's Margins a few seconds apart around the playhead, so Now lists
    /// them under Nearby Margins and draws the auto-play switch.
    private func makePodcastModelWithNearbyMargins(count: Int) -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory
            .appendingPathComponent("floating-cards-\(UUID().uuidString).sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        var item = ItemDetailState(id: "floating-podcast", title: "An episode about the harbour", text: "")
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
        let layer = ImportedCommentaryLayer(id: "floating-friend", itemId: model.selectedItem.id,
            packageDigest: "digest-\(UUID().uuidString)", packageId: "package",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "An episode about the harbour"),
            displayLabel: "Samantha", importedAt: Date(), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: false, revealMode: .companion)
        let records = (0..<count).map { index in
            ImportedCommentaryInterjection(id: "floating-friend-\(index)", layerId: layer.id,
                packageScopedId: "floating-friend-\(index)", createdAt: Date(),
                anchorEvidence: PortableAnchorEvidence(anchorType: .media),
                approvedTranscript: "Margin \(index + 1): the harbour trust paid for this survey.", audioPath: nil,
                audioDurationMs: 2_000,
                resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified,
                                                     localMediaTimeMs: 1_170_000 + index * 10_000, confidence: 1))
        }
        model.selectedItem.importedCommentaryLayers = [layer]
        model.selectedItem.importedCommentaryInterjections = [layer.id: records]
        // Nearby Margins draws these rows. No library is open here, so nothing refreshes them away.
        model.sharedMarginRows = records.map { SharedMarginRow(interjection: $0, layer: layer, itemTitle: "An episode about the harbour") }
        // An item with a friend's unheard Margins opens on the Margins tab (#3216); these tests are about Now.
        model.playbackOpening.requestNow(itemId: model.selectedItem.id)
        return model
    }

    /// A long article paused at its middle with a friend's Margin on it: its scene can offer Back to playing.
    private func makeArticleModel() -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory
            .appendingPathComponent("floating-cards-\(UUID().uuidString).sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        let text = (1...60).map { "Sentence number \($0) of a long article that keeps going." }.joined(separator: " ")
        let article = ItemDetailState(id: "floating-article", title: "A long article", text: text)
        model.selectedItem = article.includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.itemTextTTS.rawValue
        snapshot.status = .paused
        snapshot.currentTextStart = text.count / 2
        model.snapshot = snapshot
        let layer = ImportedCommentaryLayer(id: "floating-friend", itemId: model.selectedItem.id,
            packageDigest: "digest-\(UUID().uuidString)", packageId: "package",
            itemIdentity: SharedItemIdentity(itemType: .text, title: "A long article"),
            displayLabel: "Samantha", importedAt: Date(), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: false, revealMode: .companion)
        model.selectedItem.importedCommentaryLayers = [layer]
        model.selectedItem.importedCommentaryInterjections = [layer.id: [
            ImportedCommentaryInterjection(id: "floating-friend-0", layerId: layer.id,
                packageScopedId: "floating-friend-0", createdAt: Date(),
                anchorEvidence: PortableAnchorEvidence(anchorType: .text),
                approvedTranscript: "The harbour trust paid for this survey.", audioPath: nil, audioDurationMs: 2_000,
                resolution: ImportedAnchorResolution(evidenceClass: .articleTextVerified,
                                                     localStartChar: text.count / 2, localEndChar: text.count / 2 + 20, confidence: 1)),
        ]]
        model.playbackOpening.requestNow(itemId: model.selectedItem.id) // as in the podcast model
        return model
    }

    /// The friend's Margin waiting for a tap: its card, with Listen and Dismiss, floats over Now.
    private func friendsPrompt(_ model: Gate1AppModel) -> ImportedCommentaryPrompt? {
        guard let layer = model.selectedItem.importedCommentaryLayers.first,
              let records = model.selectedItem.importedCommentaryInterjections[layer.id],
              let record = records.last else { return nil }
        return ImportedCommentaryPrompt(layer: layer, interjection: record, index: records.count, count: records.count)
    }

    // MARK: - Mounting

    private func mount(_ model: Gate1AppModel, size: CGSize, textSize: DynamicTypeSize,
                       scene nowScene: NowSceneController? = nil, stack: StackFrame? = nil) throws -> MountedTree {
        // The host app holds its main thread to an iPhone's 1 MB stack (#5995), as `PlaybackPaneSwitchReachTests` does.
        _ = try XCTUnwrap(IPhoneStackLimit.installedMainThreadGuard, "the iPhone stack limit is not installed in the test host (#5995)")
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let sceneController = nowScene ?? NowSceneController()
        let host = UIHostingController(rootView: AnyView(
            PlaybackScreen(nowScene: sceneController, floatingStackMoved: { stack?.rect = $0 })
                .environmentObject(model).environmentObject(Build23SharingCoordinator(model: model))
                .environment(\.dynamicTypeSize, textSize)
                .environment(\.verticalSizeClass, size.width > size.height ? .compact : .regular)))
        host.traitOverrides.verticalSizeClass = size.width > size.height ? .compact : .regular
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }
}
