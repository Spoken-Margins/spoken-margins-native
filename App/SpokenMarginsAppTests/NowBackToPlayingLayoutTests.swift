@testable import SessionKit
import Combine
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Mounts the real playback screen with the Now passage scrolled away, so "Back to playing" shows, puts a Recent Margins
/// row at the bottom edge of the Now scroll view, and asks whether the button covers it (#5457).
///
/// The button was an overlay on the scroll view's bottom edge, and the passage's 96-point bottom padding only protected
/// its own last row. Recent Margins sit above the passage in the same scroll (#4453), so a row scrolled to the bottom edge
/// sat under the button. The Test Desk saw it on PR #5456. The button now has its own band along the bottom, and the
/// page's content ends above it.
@MainActor
final class NowBackToPlayingLayoutTests: XCTestCase {
    private var automationWasEnabled: Int32?

    override func setUp() async throws {
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override func tearDown() async throws {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
    }

    private static let layouts: [(name: String, size: CGSize, landscape: Bool)] = [
        ("portrait SE", CGSize(width: 375, height: 667), false),
        ("landscape SE", CGSize(width: 667, height: 375), true),
    ]
    private static let textSizes: [DynamicTypeSize] = [.large, .accessibility3, .accessibility5]

    func testBackToPlayingNeverCoversARecentMarginsRow() async throws {
        for layout in Self.layouts {
            for textSize in Self.textSizes {
                try await assertRowClearOfBackToPlaying(layout: layout, textSize: textSize)
            }
        }
    }

    private func assertRowClearOfBackToPlaying(
        layout: (name: String, size: CGSize, landscape: Bool), textSize: DynamicTypeSize
    ) async throws {
        let place = "\(layout.name) at \(textSize)"
        let model = makeArticleModel()
        let scene = NowSceneController()
        let mounted = try mount(model, scene: scene, size: layout.size, textSize: textSize, landscape: layout.landscape)
        defer { mounted.close() }
        if layout.landscape {
            // The screen has no safe area of its own, and its navigation bar is a landscape phone's.
            try await pollUntil("\(place): the screen is laid out as a landscape phone's",
                                detail: { "screen \(Self.screenFrame(of: mounted)), its safe area "
                                    + "\(Self.screenSafeArea(of: mounted)), bar bottom \(Self.navigationBarBottom(in: mounted.window))" }) {
                let bar = Self.navigationBarBottom(in: mounted.window) - Self.screenFrame(of: mounted).minY
                return Self.screenSafeArea(of: mounted) == .zero && bar > 0 && bar <= Self.compactBarMost
            }
        }

        let marginID = "now-back-margin-2"
        let rowID = "playback.now.recent.\(marginID)"
        let starID = "\(rowID).star"
        // The scene is built by the passage when it appears, and the first follow scroll puts the lit sentence on screen
        // (the Recent Margins rows then sit above it, off the top).
        try await pollUntil("\(place): the Now scene has a playing sentence") {
            scene.state?.playingSentenceID != nil
        }
        _ = try await mounted.waitForNode("\(place): the second Recent Margins row") { $0.identifier == rowID }
        let row = try XCTUnwrap(mounted.windowNodes().first { $0.identifier == rowID })
        let scrollView = try XCTUnwrap(Self.nowScrollView(in: mounted.window, holding: row.frame),
                                       "\(place): no scroll view holds the Recent Margins row")
        try await waitForScrollToSettle(scrollView)
        func backIsShown() -> Bool { mounted.windowNodes().contains { $0.identifier == "playback.now.passage.back" } }
        func sceneState() -> String {
            "text area \(scene.visibleHeight) pt, offers \(String(describing: scene.state?.offersBackToPlaying)), "
                + "button shown \(backIsShown())"
        }
        try await pollUntil("\(place): the text area's height is known with Back to playing hidden, or it has no room",
                            steadyPolls: 10, detail: sceneState) {
            scene.visibleHeight < TapTarget.minimum || !backIsShown()
        }
        // In landscape on the smallest phone at the default text size, the dock takes nearly the whole screen and the
        // Now pane gets less than a tap target of height, so no row can be on screen to be covered. That is the dock's
        // size, not the band's. Only this layout may be that short. There the band still has to come and go, and the
        // screen has to come to rest after each.
        guard scene.visibleHeight >= TapTarget.minimum else {
            XCTAssertTrue(layout.landscape && textSize == .large, "\(place): no room for a row: \(sceneState())")
            print("\(place): no room for a row, \(sceneState())")
            print("DIAG5514 \(place): " + Self.diagnostics(mounted: mounted, scrollView: scrollView, scene: scene))
            try await pollUntil("\(place): following stops", steadyPolls: 5, detail: sceneState) {
                if scene.state?.offersBackToPlaying != true { scene.listenerScrolled() }
                return scene.state?.offersBackToPlaying == true
            }
            scene.backToPlaying()
            try await pollUntil("\(place): following resumes", steadyPolls: 5, detail: sceneState) {
                scene.state?.offersBackToPlaying == false
            }
            return
        }
        // A PDF card's height is capped by the text area's height, so the band coming or going must not move it, or
        // every card resizes as a drag starts and again as following resumes (audit of #5479).
        let heightWithoutBand = scene.visibleHeight
        var heightsSeen: [Double] = []
        let heightWatch = scene.$visibleHeight.sink { heightsSeen.append($0) }
        defer { heightWatch.cancel() }

        // Then the listener scrolls away. A follow scroll that comes to rest with the lit sentence on screen turns
        // following back on, so scroll away again until Back to playing holds.
        try await pollUntil("\(place): Back to playing shows and stays", steadyPolls: 5) {
            if scene.state?.offersBackToPlaying != true { scene.listenerScrolled() }
            return scene.state?.offersBackToPlaying == true
                && mounted.windowNodes().contains { $0.identifier == "playback.now.passage.back" }
        }
        try await waitForScrollToSettle(scrollView)
        print("DIAG5514 \(place): " + Self.diagnostics(mounted: mounted, scrollView: scrollView, scene: scene))

        // Put the lower edge of the row's star (or the row, if it has no star) 4 points above the bottom of what the
        // scroll view shows: above its bottom insets, which are the dock and the band.
        let anchorID = mounted.windowNodes().contains { $0.identifier == starID } ? starID : rowID
        let anchorFrame = try XCTUnwrap(mounted.windowNodes().first { $0.identifier == anchorID }?.frame)
        let scrollFrame = scrollView.convert(scrollView.bounds, to: mounted.window)
        let anchorBottomInContent = anchorFrame.maxY - scrollFrame.minY + scrollView.contentOffset.y
        let target = CGPoint(x: scrollView.contentOffset.x,
                             y: anchorBottomInContent + 4 - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        scrollView.setContentOffset(target, animated: false)
        try await pollUntil("\(place): the row reaches the bottom edge of what the scroll view shows") {
            let edge = Self.shownFrame(of: scrollView, in: mounted.window).maxY - 4
            return mounted.windowNodes().first { $0.identifier == anchorID }.map { abs($0.frame.maxY - edge) < 2 } ?? false
        }
        XCTAssertEqual(scene.state?.offersBackToPlaying, true, "\(place): Back to playing must still be offered")

        let nodes = mounted.windowNodes()
        let back = try XCTUnwrap(nodes.first { $0.identifier == "playback.now.passage.back" },
                                 "\(place): Back to playing went away after the scroll")
        let rowNow = try XCTUnwrap(nodes.first { $0.identifier == rowID }, "\(place): the row went away after the scroll")
        let shown = Self.shownFrame(of: scrollView, in: mounted.window)
        XCTAssertGreaterThanOrEqual(back.frame.minY, shown.maxY - 0.5,
                                    "\(place): Back to playing \(back.frame) stands over what the page shows \(shown)")
        XCTAssertLessThanOrEqual(back.frame.maxY, Self.screenFrame(of: mounted).maxY + 0.5, "\(place): Back to playing must stay on screen")
        XCTAssertFalse(back.frame.intersects(rowNow.frame),
                       "\(place): Back to playing \(back.frame) covers the Recent Margins row \(rowNow.frame)")
        if let star = nodes.first(where: { $0.identifier == starID }) {
            XCTAssertFalse(back.frame.intersects(star.frame),
                           "\(place): Back to playing \(back.frame) covers the row's star \(star.frame)")
        }
        if layout.landscape, textSize.isAccessibilitySize {
            XCTAssertAtLeastPoints(shown.height, TapTarget.minimum,
                                   "\(place): the Now page shows \(shown.height) pt above a \(back.frame.height) pt button, "
                                       + "less than a row's tap target")
        }

        // Back to playing: following resumes and the band goes. Neither its coming nor its going changes the height.
        scene.backToPlaying()
        try await pollUntil("\(place): Back to playing goes once following resumes", steadyPolls: 5) {
            !mounted.windowNodes().contains { $0.identifier == "playback.now.passage.back" }
        }
        let moved = heightsSeen.filter { abs($0 - heightWithoutBand) >= 1 }
        XCTAssertTrue(moved.isEmpty,
                      "\(place): the text area was \(heightWithoutBand) pt and became \(moved) as the band came and went")
    }

    // MARK: - Helpers

    /// The tallest a landscape phone's navigation bar is, from the screen's top. A compact bar is about 32 pt; 60 also
    /// lets a regular 54 pt bar through, but never the 116 pt one drawn under the test device's Dynamic Island.
    private static let compactBarMost: CGFloat = 60

    /// The playback screen's frame in window points: the whole window, or the landscape phone's screen inside it.
    private static func screenFrame(of mounted: MountedTree) -> CGRect {
        (mounted.window.rootViewController as? LandscapePhoneContainer)?.host.view.frame ?? mounted.window.bounds
    }

    private static func screenSafeArea(of mounted: MountedTree) -> UIEdgeInsets {
        (mounted.window.rootViewController as? LandscapePhoneContainer)?.host.view.safeAreaInsets ?? .zero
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

    /// Temporary (#5514, removed before arming): where each part of the screen sits.
    private static func diagnostics(mounted: MountedTree, scrollView: UIScrollView, scene: NowSceneController) -> String {
        func bar(_ view: UIView) -> UINavigationBar? {
            if let bar = view as? UINavigationBar, !bar.isHidden { return bar }
            for sub in view.subviews { if let bar = bar(sub) { return bar } }
            return nil
        }
        let navBottom = bar(mounted.window).map { $0.convert($0.bounds, to: mounted.window).maxY } ?? -1
        let nodes = mounted.windowNodes()
        func frame(_ id: String) -> String { nodes.first { $0.identifier == id }.map { "\($0.frame)" } ?? "none" }
        let scrollFrame = scrollView.convert(scrollView.bounds, to: mounted.window)
        return "nav bottom \(navBottom); switch \(frame("playback.viewSwitch")); dock \(frame("playback.controls")); "
            + "play \(frame("playback.play.button")); back \(frame("playback.now.passage.back")); "
            + "now scroll \(scrollFrame) insets \(scrollView.adjustedContentInset); text area \(scene.visibleHeight)"
    }

    /// The part of the scroll view that shows content: its frame less the insets the bars, the dock and the band take.
    private static func shownFrame(of scrollView: UIScrollView, in window: UIWindow) -> CGRect {
        scrollView.convert(scrollView.bounds.inset(by: scrollView.adjustedContentInset), to: window)
    }

    /// The Now pane's page scroll view: the tallest scroll view whose content holds the row, which may be scrolled off
    /// screen.
    private static func nowScrollView(in window: UIWindow, holding frame: CGRect) -> UIScrollView? {
        var found: [UIScrollView] = []
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView, !scroll.isHidden, scroll.bounds.height > 0 {
                let content = scroll.convert(CGRect(origin: .zero, size: scroll.contentSize), to: window)
                if content.contains(CGPoint(x: frame.midX, y: frame.midY)) { found.append(scroll) }
            }
            view.subviews.forEach(walk)
        }
        walk(window)
        return found.max { $0.bounds.height < $1.bounds.height }
    }

    /// The first follow scroll may still be moving when the listener scrolls away; wait until the offset holds still.
    private func waitForScrollToSettle(_ scrollView: UIScrollView) async throws {
        var last = scrollView.contentOffset.y
        var steady = 0
        let pollDeadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < pollDeadline, steady < 5 {
            try await Task.sleep(for: .milliseconds(30))
            let now = scrollView.contentOffset.y
            steady = abs(now - last) < 0.5 ? steady + 1 : 0
            last = now
        }
    }

    /// Waits on state, not the clock: true for `steadyPolls` polls running. The deadline is only a ceiling.
    private func pollUntil(_ description: String, steadyPolls: Int = 1, detail: () -> String = { "" },
                           _ condition: () -> Bool) async throws {
        var steady = 0
        let pollDeadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < pollDeadline {
            steady = condition() ? steady + 1 : 0
            if steady >= steadyPolls { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for \(description). \(detail())")
        throw Timeout()
    }

    private struct Timeout: Error {}

    private func makeArticleModel() -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory
            .appendingPathComponent("now-back-\(UUID().uuidString).sqlite")
        // No bootstrap, playback or database reset: only the screen's published inputs.
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        let text = (1...60).map { "Sentence number \($0) of a long article that keeps going." }.joined(separator: " ")
        var article = ItemDetailState(id: "now-back-article", title: "A long article", text: text)
        article.interjections = (1...2).map { index in
            Interjection(id: "now-back-margin-\(index)", itemId: article.id, sessionId: "session-test",
                targetType: .item, targetId: article.id, createdAt: Date(), roughPercent: index * 20,
                anchor: Anchor(anchorType: .text, startChar: 0, endChar: 5, anchorBefore: "Before", anchorAfter: "After"),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed",
                transcript: "A written Margin, number \(index), long enough to take two lines of the row.",
                cleanedTranscript: nil, displayText: nil, status: "active")
        }
        model.selectedItem = article.includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.itemTextTTS.rawValue
        snapshot.status = .paused
        snapshot.currentTextStart = text.count / 2
        model.snapshot = snapshot
        return model
    }

    private func mount(_ model: Gate1AppModel, scene: NowSceneController, size: CGSize, textSize: DynamicTypeSize,
                       landscape: Bool) throws -> MountedTree {
        let windowScene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = windowScene.windows.first { $0.isKeyWindow }
        let screen = PlaybackScreen(nowScene: scene)
            .environmentObject(model)
            .environment(\.dynamicTypeSize, textSize)
            .environment(\.verticalSizeClass, landscape ? .compact : .regular)
        let host = UIHostingController(rootView: AnyView(screen))
        let window = UIWindow(windowScene: windowScene)
        if landscape {
            // A phone in landscape has no status bar or home indicator, a compact navigation bar, and a screen that sits
            // under that bar (#5514). The test device is a portrait iPhone 17: a window at its top got the Dynamic
            // Island's 62 pt and a regular 54 pt bar, 116 pt over a screen told to ignore them, which no landscape phone
            // has. So the screen is mounted inside the device's safe area, where it has none of its own, UIKit gets
            // compact traits, and the screen keeps the bar's safe area, as in the app.
            host.traitOverrides.verticalSizeClass = .compact
            let device = previousKeyWindow?.safeAreaInsets ?? .zero
            window.frame = CGRect(x: 0, y: 0, width: size.width, height: size.height + device.top + device.bottom)
            window.rootViewController = LandscapePhoneContainer(host: host)
        } else {
            host.safeAreaRegions = []
            window.frame = CGRect(origin: .zero, size: size)
            window.rootViewController = host
        }
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }
}

private extension MountedTree {
    /// The nodes with their frames in the window's points. Accessibility frames are in the screen's, and a landscape
    /// window here starts below the top of the screen (#5514).
    func windowNodes() -> [AccessibilityNode] {
        nodes().map { node in
            AccessibilityNode(label: node.label, identifier: node.identifier, traits: node.traits,
                              frame: window.convert(node.frame, from: window.screen.coordinateSpace),
                              inputLabels: node.inputLabels)
        }
    }
}

/// Holds the playback screen inside the test device's safe area, so the screen has none of its own, as a phone in
/// landscape has none at its top or bottom (#5514).
private final class LandscapePhoneContainer: UIViewController {
    let host: UIViewController

    init(host: UIViewController) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        host.view.frame = view.bounds.inset(by: view.safeAreaInsets)
    }
}
