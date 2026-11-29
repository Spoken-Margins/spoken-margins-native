@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #5458: at accessibility text sizes the playback dock scrolled as one piece, anchored at the bottom (#1933), so the
/// Now / Timeline / Margins switch at its top sat above the dock's visible area. The Test Desk found it in the
/// accessibility tree but not on screen and not tappable at accessibility-large. The switch is now pinned above the
/// dock's scroll. This mounts the real playback screen at three text sizes, two item kinds and three window shapes, and
/// reads each slot's frame from the accessibility tree.
///
/// "On screen" is checked against the dock's height cap: the dock is held to the bottom `BoundedDockHeight.maxFraction`
/// of the window at accessibility sizes (plus at most the scrolling rows' floor in a short landscape window), so a slot
/// above that line is scrolled out of the dock's view, even though its frame is still inside the window.
@MainActor
final class PlaybackPaneSwitchReachTests: XCTestCase {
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
        ("iPhone SE portrait", CGSize(width: 375, height: 667)),
        ("iPhone SE landscape", CGSize(width: 667, height: 375)),
        ("iPad portrait", CGSize(width: 820, height: 1180)),
    ]

    private static let sizes: [DynamicTypeSize] = [.large, .accessibility3, .accessibility5]

    private static let slots = ["playback.now.button", "playback.timeline.button", "playback.margins.button"]

    func testPaneSwitchIsOnScreenAndTappableAtEveryTextSizeForAnArticle() async throws {
        try await assertSwitchReachable(kind: "article", build: makeArticleModel)
    }

    func testPaneSwitchIsOnScreenAndTappableAtEveryTextSizeForAPodcast() async throws {
        try await assertSwitchReachable(kind: "podcast", build: makePodcastModel)
    }

    // MARK: - Assertion

    private func assertSwitchReachable(kind: String, build: () -> Gate1AppModel) async throws {
        for window in Self.windows {
            // At standard sizes the dock is not bounded and was never the fault; a short landscape window at `.large`
            // is outside this issue, so it is left to the other sizes.
            for size in Self.sizes where size.isAccessibilitySize || window.size.height > window.size.width {
                let place = "\(kind), \(window.name), \(size)"
                let mounted = try mount(build(), size: window.size, textSize: size)
                defer { mounted.close() }
                let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                // The tree must be there first, so an empty tree fails for that reason and not as a missing switch.
                _ = try await tree.waitForNode("the play button in \(place)") { $0.identifier == "playback.play.button" }

                // The dock settles over a few layout passes as it measures its rows; wait for that state, with a
                // ceiling, then assert on what was last seen.
                var last: [String: CGRect] = [:]
                var play = CGRect.null
                let pollDeadline = ContinuousClock.now + .seconds(10)
                repeat {
                    let nodes = tree.nodes()
                    last = Dictionary(nodes.compactMap { node in
                        node.identifier.flatMap { Self.slots.contains($0) ? ($0, node.frame) : nil }
                    }, uniquingKeysWith: { first, _ in first })
                    play = nodes.first { $0.identifier == "playback.play.button" }?.frame ?? .null
                    if last.count == Self.slots.count,
                       last.values.allSatisfy({ Self.isReachable($0, play: play, window: window.size, size: size) }) { break }
                    try await Task.sleep(for: .milliseconds(50))
                } while ContinuousClock.now < pollDeadline

                for slot in Self.slots {
                    guard let frame = last[slot] else {
                        XCTFail("\(place): \(slot) is not in the accessibility tree")
                        continue
                    }
                    let bounds = CGRect(origin: .zero, size: window.size)
                    XCTAssertTrue(bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame),
                                  "\(place): \(slot) at \(frame) is outside the \(window.size) window")
                    XCTAssertAtLeastPoints(frame.height, TapTarget.minimum, "\(place): \(slot) is \(frame.height) pt tall")
                    if size.isAccessibilitySize {
                        let top = Self.dockTop(window: window.size, slotHeight: frame.height)
                        XCTAssertGreaterThanOrEqual(frame.minY, top - 0.5,
                                                    "\(place): \(slot) starts at y \(frame.minY), above the dock's visible "
                                                    + "top at \(top), so it is scrolled out of view")
                    }
                }
                XCTAssertTrue(CGRect(origin: .zero, size: window.size).insetBy(dx: -0.5, dy: -0.5).contains(play),
                              "\(place): the play button at \(play) is not fully in the window")
            }
        }
    }

    private static func isReachable(_ frame: CGRect, play: CGRect, window: CGSize, size: DynamicTypeSize) -> Bool {
        let bounds = CGRect(origin: .zero, size: window).insetBy(dx: -0.5, dy: -0.5)
        guard bounds.contains(frame), !play.isNull, bounds.contains(play),
              PointSizeCheck.meets(frame.height, atLeast: TapTarget.minimum) else { return false }
        return !size.isAccessibilitySize || frame.minY >= dockTop(window: window, slotHeight: frame.height) - 0.5
    }

    /// The highest point the dock may reach at accessibility sizes: the cap, or, in a window too short for the pinned
    /// switch and the scrolling rows' floor under it, the switch, its gap, the floor and the dock's padding, with a few
    /// points of slack for the switch's own frame around its slots.
    private static func dockTop(window: CGSize, slotHeight: CGFloat) -> CGFloat {
        let cap = window.height * CGFloat(BoundedDockHeight.maxFraction)
        let floorCase = slotHeight + 8 + PlaybackPositionSlider.rowGapOverlap + CGFloat(BoundedDockHeight.scrollingFloor) + 8
        return window.height - max(cap, floorCase)
    }

    // MARK: - Models

    private func makeModel() -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory
            .appendingPathComponent("pane-switch-reach-\(UUID().uuidString).sqlite")
        // No bootstrap, playback or database reset: only the screen's published inputs.
        return Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
    }

    private func makeArticleModel() -> Gate1AppModel {
        let model = makeModel()
        let text = (1...60).map { "Sentence number \($0) of a long article that keeps going." }.joined(separator: " ")
        model.selectedItem = ItemDetailState(id: "reach-article", title: "A long article", text: text).includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.itemTextTTS.rawValue
        snapshot.status = .paused
        snapshot.currentTextStart = text.count / 2
        model.snapshot = snapshot
        return model
    }

    private func makePodcastModel() -> Gate1AppModel {
        let model = makeModel()
        var item = ItemDetailState(id: "reach-podcast", title: "An episode", text: "")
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
        return model
    }

    // MARK: - Mounting

    private func mount(_ model: Gate1AppModel, size: CGSize, textSize: DynamicTypeSize) throws -> Mounted {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let host = UIHostingController(rootView: AnyView(
            PlaybackScreen().environmentObject(model).environment(\.dynamicTypeSize, textSize)))
        // Measure the screen itself, without the test device's own safe areas.
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return Mounted(window: window, previousKeyWindow: previousKeyWindow)
    }

    @MainActor
    private struct Mounted {
        let window: UIWindow
        let previousKeyWindow: UIWindow?

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }
    }
}
