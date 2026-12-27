@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// The sample paper's Timeline, in the real player, keeps answering while its chapters are opened and it is scrolled
/// (#6988). The app froze there for good: the rows were in a lazy stack, whose guess at the height of the rows off screen
/// changed with every layout pass.
///
/// The freeze needed the sample's own rows, so this runs the real paper through the real import. Each round is a new
/// screen: once its chapters are open a Timeline has settled. With the lazy stack it froze within three rounds, most times.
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

    func testProbeFixed1() async throws { try await openAndScroll(rounds: 100) }
    func testProbeFixed2() async throws { try await openAndScroll(rounds: 100) }
    func testZLazy1() async throws { TimelineProbe.lazy = true; defer { TimelineProbe.lazy = false }; try await openAndScroll(rounds: 8) }
    func testZLazy2() async throws { TimelineProbe.lazy = true; defer { TimelineProbe.lazy = false }; try await openAndScroll(rounds: 8) }
    func testZLazy3() async throws { TimelineProbe.lazy = true; defer { TimelineProbe.lazy = false }; try await openAndScroll(rounds: 8) }

    private func openAndScroll(rounds: Int) async throws {
        executionTimeAllowance = 180
        let started = ContinuousClock.now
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
            if ContinuousClock.now - started > .seconds(110) { break }
            print("TLPROBE lazy \(TimelineProbe.lazy) round \(round) of \(rounds) gap \(watch.longestGap)"); fflush(stdout)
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
                    // One opened above can move the next one, and with a lazy stack take it off the screen.
                    guard root.tree.press({ $0.identifier == chapter }) else { continue }
                    opened += 1
                    try await Task.sleep(for: Self.stop)
                }
            }
            XCTAssertGreaterThan(opened, 0, "round \(round): a chapter was opened")
            XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height * 2, "round \(round): the rail is there to scroll")

            // Follow playback finds the playing row though it is far off screen.
            let away = scroll.contentOffset.y
            XCTAssertTrue(root.tree.press { $0.identifier == "timeline.followPlayback.button" }, "round \(round): Follow playback")
            try await wait("round \(round): Follow playback went back to the playing row", 10) { scroll.contentOffset.y < away - 300 }
        }
    }

    /// A Timeline longer than what is built at once (`ExperienceTimelineRailScreen.firstRows`) gets all its rows, unasked.
    func testALongTimelineBuildsEveryRow() async throws {
        let sections = 150
        let folder = FileManager.default.temporaryDirectory.appending(path: "long-timeline-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "Many sections.md")
        try (1...sections).map { "## Section number \($0)\n\nA sentence or two about part \($0) of it. And one more." }
            .joined(separator: "\n\n").write(to: file, atomically: true, encoding: .utf8)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.beginObsidianMarkdownImport(urls: [file], securityScopedURLs: [], openImportedItemWhenFinished: true)
        try await wait("the file was imported", 60) { model.selectedItem.title == "Many sections" && !model.isImportingSources }
        _ = model.startItem(id: model.selectedItem.id)
        model.openPlayback()
        try await wait("the player opened", 20) { model.screen == .playback }
        model.pause()
        let root = try RootMount(model: model)
        defer { root.close() }
        try await wait("the Timeline tab", 20) { root.tree.press { $0.identifier == "playback.timeline.button" } }
        try await wait("the last section's row", 30) {
            root.tree.nodes().contains { $0.label?.contains("Section number \(sections)") == true }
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
