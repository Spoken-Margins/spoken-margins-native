@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// The sample paper's Timeline, in the real player, keeps answering while its chapters are opened and it is scrolled
/// (#6988). The app froze there for good: the rows were a lazy stack inside the screen's plain stack, and one layout pass
/// after another changed its mind about how tall the rows off screen are.
///
/// The freeze needed the sample's own rows, with the pictures of its two tables arriving as a chapter opened, so this runs
/// the real paper through the real import. Each round is a new screen: once its chapters are open a Timeline has settled.
@MainActor
final class TimelineScrollSettlesTests: XCTestCase {
    private var automationWas: Int32?
    private var termsWere: [(String, Any?)] = []

    override func setUp() async throws {
        automationWas = AccessibilityAutomation.enable()
        termsWere = [SpokenMarginsTerms.acceptanceVersionKey, SpokenMarginsTerms.acceptanceDateKey]
            .map { ($0, UserDefaults.standard.object(forKey: $0)) }
        SpokenMarginsTerms.recordAcceptance()
    }

    override func tearDown() async throws {
        if let automationWas { AccessibilityAutomation.set(automationWas) }
        for (key, value) in termsWere {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    func testOpeningChaptersAndScrollingTheSamplePaperKeepsTheAppAnswering() async throws {
        try await openAndScroll(rounds: 8)
    }

    private func openAndScroll(rounds: Int) async throws {
        executionTimeAllowance = 180
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let url = try XCTUnwrap(FirstRunSamplePaper.bundledURL)
        model.beginObsidianMarkdownImport(urls: [url], securityScopedURLs: [], openImportedItemWhenFinished: true)
        try await wait("the sample was imported", 60) {
            model.selectedItem.title.lowercased().contains("ten simple rules") && !model.isImportingSources
        }
        _ = model.startItem(id: model.selectedItem.id)
        model.openPlayback()
        try await wait("the player opened", 20) { model.screen == .playback }
        model.pause()

        // A freeze never ends, so the watch prints where the main thread is stuck and stops the process.
        let watch = MainThreadResponsivenessWatch(label: "the Timeline while it is scrolled", hangLimit: 12)
        defer { watch.finish() }
        for round in 1...rounds {
            let root = try RootMount(model: model)
            defer { root.close() }
            try await wait("round \(round): the Timeline tab", 20) { root.tree.press { $0.identifier == "playback.timeline.button" } }
            try await wait("round \(round): the rail", 20) { !self.closedChapters(in: root.tree).isEmpty }
            let scroll = try XCTUnwrap(Self.tallestScrollView(in: root.tree.window))
            var opened = 0
            for y in [-scroll.adjustedContentInset.top, 184, 484, 784, 1_084] {
                scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                try await Task.sleep(for: Self.stop)
                guard y < 400 else { continue }
                for chapter in closedChapters(in: root.tree) {
                    XCTAssertTrue(root.tree.press { $0.identifier == chapter }, "round \(round): \(chapter) opens")
                    opened += 1
                    try await Task.sleep(for: Self.stop)
                }
            }
            XCTAssertGreaterThan(opened, 0, "round \(round): a chapter was opened")
            XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height * 2, "round \(round): the rail is there to scroll")

            // Follow playback finds the playing row though it is far off screen, where a lazy stack has not built it.
            let away = scroll.contentOffset.y
            XCTAssertTrue(root.tree.press { $0.identifier == "timeline.followPlayback.button" }, "round \(round): Follow playback")
            try await wait("round \(round): Follow playback went back to the playing row", 10) { scroll.contentOffset.y < away - 300 }
        }
    }

    /// The pace of the run that froze: long enough for a chapter to be opening and a picture arriving at the next stop.
    /// It decides nothing by itself; every check waits for its own condition.
    private static let stop = Duration.milliseconds(350)

    private func closedChapters(in tree: MountedTree) -> [String] {
        tree.nodes().filter { $0.label == "Expand" }.compactMap(\.identifier).filter { $0.hasPrefix("timeline.chapter.fold.") }
    }

    private static func tallestScrollView(in root: UIView) -> UIScrollView? {
        var found: [UIScrollView] = []
        func visit(_ view: UIView) {
            if let scroll = view as? UIScrollView, !(view is UITextView), scroll.bounds.height > 150 { found.append(scroll) }
            view.subviews.forEach(visit)
        }
        visit(root)
        return found.max { $0.contentSize.height < $1.contentSize.height }
    }

    private func wait(_ what: String, _ seconds: Double, _ done: @MainActor () -> Bool) async throws {
        // Asked once each time: some of these press a control.
        var met = false
        try await pollUntil(timeout: .seconds(seconds), pollEvery: .milliseconds(50)) {
            met = done()
            return met
        }
        if met { return }
        XCTFail("never: \(what)")
        throw CancellationError()
    }
}
