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
/// sat under the button. The Test Desk saw it on PR #5456. The button now sits in its own band under the scroll view.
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

        let marginID = "now-back-margin-2"
        let rowID = "playback.now.recent.\(marginID)"
        let starID = "\(rowID).star"
        // The scene is built by the passage when it appears, and the first follow scroll puts the lit sentence on screen
        // (the Recent Margins rows then sit above it, off the top).
        try await pollUntil("\(place): the Now scene has a playing sentence") {
            scene.state?.playingSentenceID != nil
        }
        let row = try await mounted.waitForNode("\(place): the second Recent Margins row") { $0.identifier == rowID }
        let scrollView = try XCTUnwrap(Self.nowScrollView(in: mounted.window, holding: row.frame),
                                       "\(place): no scroll view holds the Recent Margins row")
        try await waitForScrollToSettle(scrollView)
        try await pollUntil("\(place): the scene knows its text area's height, with Back to playing hidden") {
            scene.visibleHeight > 0 && !mounted.nodes().contains { $0.identifier == "playback.now.passage.back" }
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
                && mounted.nodes().contains { $0.identifier == "playback.now.passage.back" }
        }
        try await waitForScrollToSettle(scrollView)

        // Put the lower edge of the row's star (or the row, if it has no star) 4 points above the scroll view's bottom.
        let anchorID = mounted.nodes().contains { $0.identifier == starID } ? starID : rowID
        let anchorFrame = try XCTUnwrap(mounted.nodes().first { $0.identifier == anchorID }?.frame)
        let scrollFrame = scrollView.convert(scrollView.bounds, to: mounted.window)
        let anchorBottomInContent = anchorFrame.maxY - scrollFrame.minY + scrollView.contentOffset.y
        let target = CGPoint(x: scrollView.contentOffset.x, y: anchorBottomInContent + 4 - scrollView.bounds.height)
        scrollView.setContentOffset(target, animated: false)
        try await pollUntil("\(place): the row reaches the scroll view's bottom edge") {
            let edge = scrollView.convert(scrollView.bounds, to: mounted.window).maxY - 4
            return mounted.nodes().first { $0.identifier == anchorID }.map { abs($0.frame.maxY - edge) < 2 } ?? false
        }
        XCTAssertEqual(scene.state?.offersBackToPlaying, true, "\(place): Back to playing must still be offered")

        let nodes = mounted.nodes()
        let back = try XCTUnwrap(nodes.first { $0.identifier == "playback.now.passage.back" },
                                 "\(place): Back to playing went away after the scroll")
        let rowNow = try XCTUnwrap(nodes.first { $0.identifier == rowID }, "\(place): the row went away after the scroll")
        let finalScrollFrame = scrollView.convert(scrollView.bounds, to: mounted.window)
        XCTAssertLessThanOrEqual(back.frame.maxY, layout.size.height + 0.5, "\(place): Back to playing must stay on screen")
        XCTAssertFalse(back.frame.intersects(rowNow.frame),
                       "\(place): Back to playing \(back.frame) covers the Recent Margins row \(rowNow.frame)")
        if let star = nodes.first(where: { $0.identifier == starID }) {
            XCTAssertFalse(back.frame.intersects(star.frame),
                           "\(place): Back to playing \(back.frame) covers the row's star \(star.frame)")
        }
        if layout.landscape, textSize == .accessibility5 {
            XCTAssertAtLeastPoints(finalScrollFrame.height, TapTarget.minimum,
                                   "\(place): the Now scroll view must keep room for a row's tap target")
        }

        // Back to playing: following resumes and the band goes. Neither its coming nor its going changes the height.
        scene.backToPlaying()
        try await pollUntil("\(place): Back to playing goes once following resumes", steadyPolls: 5) {
            !mounted.nodes().contains { $0.identifier == "playback.now.passage.back" }
        }
        let moved = heightsSeen.filter { abs($0 - heightWithoutBand) >= 1 }
        XCTAssertTrue(moved.isEmpty,
                      "\(place): the text area was \(heightWithoutBand) pt and became \(moved) as the band came and went")
    }

    /// The band leaving can grow the scroll view past the scene's end, and the scroll view bounces back on its own. That
    /// bounce reports `.decelerating` with no finger on the screen; it must not stop following, or the band comes
    /// straight back and the scroll view shrinks, rests, follows, grows and bounces again (#5457, the Test Desk's hang).
    func testABounceWithNoFingerNeverBringsBackToPlayingBack() throws {
        let scene = NowSceneController()
        let text = (1...12).map { "Sentence number \($0) of a short article." }.joined(separator: " ")
        scene.reset(text: text, chapters: [])
        scene.move(offset: 0, margins: [])
        let lit = try XCTUnwrap(scene.state?.playingSentenceID, "the scene lights its first sentence")
        scene.sentencesOnScreen([lit])
        XCTAssertEqual(scene.state?.offersBackToPlaying, false, "following: no Back to playing")

        // The listener drags and lets go; the scene comes to rest with the lit sentence on screen and follows again.
        scene.scrollPhaseChanged(.interacting)
        XCTAssertEqual(scene.state?.offersBackToPlaying, true, "a finger on the screen stops following")
        scene.scrollPhaseChanged(.decelerating)
        scene.scrollPhaseChanged(.idle)
        XCTAssertEqual(scene.state?.offersBackToPlaying, false, "at rest with the lit sentence on screen, following resumes")

        // The band leaves, the scroll view grows past the end and bounces back with no finger on the screen.
        scene.scrollPhaseChanged(.decelerating)
        XCTAssertEqual(scene.state?.offersBackToPlaying, false, "a bounce with no finger must not bring the band back")
        scene.scrollPhaseChanged(.animating)
        scene.scrollPhaseChanged(.idle)
        XCTAssertEqual(scene.state?.offersBackToPlaying, false, "still following after the bounce comes to rest")
    }

    // MARK: - Helpers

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
    private func pollUntil(_ description: String, steadyPolls: Int = 1, _ condition: () -> Bool) async throws {
        var steady = 0
        let pollDeadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < pollDeadline {
            steady = condition() ? steady + 1 : 0
            if steady >= steadyPolls { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("Timed out waiting for \(description)")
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
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: windowScene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }
}
