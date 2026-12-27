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

    func finalOpeningChaptersAndScrollingTheSamplePaperKeepsTheAppAnswering() async throws {
        try await openAndScroll(rounds: 8)
    }

    func testProbeA1Plain() async throws { TimelineProbe.plain = true; try await probe("A1Plain") }
    func testProbeA2Plain() async throws { TimelineProbe.plain = true; try await probe("A2Plain") }
    func testProbeBStillReserved() async throws { TimelineProbe.animates = false; TimelineProbe.reserves = true; try await probe("BStillReserved") }
    func testProbeCStill() async throws { TimelineProbe.animates = false; try await probe("CStill") }
    func testProbeDReserved() async throws { TimelineProbe.reserves = true; try await probe("DReserved") }
    func testProbeENoPictures() async throws { TimelineProbe.pictures = false; try await probe("ENoPictures") }
    func testProbeFLazy() async throws { TimelineProbe.plain = false; try await probe("FLazy") }
    private func probe(_ name: String) async throws {
        defer { TimelineProbe.plain = false; TimelineProbe.animates = true; TimelineProbe.reserves = false; TimelineProbe.pictures = true }
        try await openAndScroll(rounds: 100, name: name)
    }

    /// Time to open a long rail and to redraw it for a playback tick, lazy against plain.
    func testProbe0OpeningCost() async throws {
        let words = try XCTUnwrap(TimelineSourceContent(text: "Some words of the source.").entries.first)
        for count in [60, 200, 600] {
            let entries = (0..<count).map { n in
                TimelineRailEntry(id: "row-\(n)", position: n, rank: 0, provenance: .source, title: "Row \(n) of a long item's Timeline",
                                  detail: "Two lines or so of the words this row stands for, as a passage or a Margin has them, number \(n).",
                                  action: .sourceText(words))
            }
            for plain in [false, true, false, true] {
                let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
                let window = UIWindow(windowScene: scene)
                window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
                func rail(_ current: Int) -> AnyView {
                    let list = PlaybackTimelineListView(entries: entries, currentIDs: ["row-\(current)"], perform: { _ in }, details: { _ in EmptyView() })
                    return AnyView(ScrollView { if plain { VStack(spacing: 0) { list } } else { LazyVStack(spacing: 0) { list } } })
                }
                let start = ContinuousClock.now
                let host = UIHostingController(rootView: rail(0))
                window.rootViewController = host
                window.isHidden = false
                window.layoutIfNeeded()
                let opened = ContinuousClock.now - start
                try await Task.sleep(for: .milliseconds(500))
                let tick = ContinuousClock.now
                host.rootView = rail(1)
                window.layoutIfNeeded()
                print("TLPROBE COST \(count) rows \(plain ? "plain" : "lazy"): open \(opened), move current \(ContinuousClock.now - tick)"); fflush(stdout)
                window.isHidden = true
                window.rootViewController = nil
            }
        }
    }

    private func openAndScroll(rounds: Int, name: String = "Final") async throws {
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
            let root = try RootMount(model: model)
            defer { root.close() }
            try await wait("round \(round): the Timeline tab", 20) { root.tree.press { $0.identifier == "playback.timeline.button" } }
            try await wait("round \(round): the rail", 20) { !self.closedChapters(in: root.tree).isEmpty }
            let scroll = try XCTUnwrap(Self.tallestScrollView(in: root.tree.window))
            var opened = 0
            for y in [-scroll.adjustedContentInset.top, 184, 484, 784, 1_084] {
                print("TLPROBE \(name) r\(round) to \(y) content \(scroll.contentSize.height)"); fflush(stdout)
                scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                try await Task.sleep(for: Self.stop)
                guard y < 400 else { continue }
                for chapter in closedChapters(in: root.tree) {
                    // One opened above can push the next off the screen, where a lazy stack takes it out.
                    guard root.tree.press({ $0.identifier == chapter }) else { continue }
                    print("TLPROBE \(name) r\(round) opened \(chapter.suffix(20))"); fflush(stdout)
                    opened += 1
                    try await Task.sleep(for: Self.stop)
                }
            }
            XCTAssertGreaterThan(opened, 0, "round \(round): a chapter was opened")
            XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height * 2, "round \(round): the rail is there to scroll")

            print("TLPROBE \(name) ROUND \(round) opened \(opened) content \(scroll.contentSize.height) gap \(watch.longestGap)"); fflush(stdout)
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
