@testable import SessionKit
import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #6988: the sample paper's Timeline stopped answering while it was scrolled. TEMPORARY probe run: measures, asserts little.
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

    func testProbeOldQuiet() async throws { try await storm(old: true, busy: 0) }
    func testProbeOldBusy() async throws { try await storm(old: true, busy: 12) }
    func testProbeNewQuiet() async throws { try await storm(old: false, busy: 0) }
    func testProbeNewBusy() async throws { try await storm(old: false, busy: 12) }

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    private final class Load: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        init(_ threads: Int) {
            for _ in 0..<threads {
                let thread = Thread { [self] in
                    var x = 1.0
                    while !lock.withLock({ stopped }) { for _ in 0..<200_000 { x = (x * 1.0000001).truncatingRemainder(dividingBy: 97) } }
                    if x == 0 { print("") }
                }
                thread.qualityOfService = .userInteractive
                thread.start()
            }
        }
        func stop() { lock.withLock { stopped = true } }
    }

    private func storm(old: Bool, busy: Int) async throws {
        executionTimeAllowance = 600
        TimelineClipPicture.probeOldRead = old
        defer { TimelineClipPicture.probeOldRead = false }
        let name = "\(old ? "old" : "new") busy \(busy)"
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let url = try XCTUnwrap(FirstRunSamplePaper.bundledURL)
        model.beginObsidianMarkdownImport(urls: [url], securityScopedURLs: [], openImportedItemWhenFinished: true)
        try await wait("import", 60) { model.selectedItem.title.lowercased().contains("ten simple rules") && !model.isImportingSources }
        let root = try RootMount(model: model)
        defer { root.close() }
        try await wait("item page", 20) { model.screen == .item }
        _ = model.startItem(id: model.selectedItem.id)
        model.openPlayback()
        try await wait("player", 20) { model.screen == .playback }
        try await Task.sleep(for: .seconds(1))
        model.pause()
        let watch = MainThreadResponsivenessWatch(label: "storm \(name)", hangLimit: 25)
        defer { watch.finish() }
        try await wait("timeline tab", 20) { root.tree.press { $0.identifier == "playback.timeline.button" } }
        try await wait("rail", 20) { root.tree.nodes().contains { $0.identifier?.hasPrefix("timeline.chapter.fold.") == true } }
        try await Task.sleep(for: .seconds(1))
        let scroll = try XCTUnwrap(self.scrollView(in: root.tree.window))
        let sizes = SizeWatch(scroll)
        let load = Load(busy)
        defer { load.stop() }
        var dice = Dice(state: 6988)
        var unsettled = 0, folds = 0, jumps = 0
        let end = ContinuousClock.now + .seconds(110)
        var round = 0
        while ContinuousClock.now < end {
            round += 1
            // A swipe: a finger's start speed, slowed frame by frame as a fling is.
            var speed = CGFloat.random(in: 300...4500, using: &dice) * (Bool.random(using: &dice) ? 1 : -1)
            let foldAt = Int.random(in: 0..<40, using: &dice)
            var frame = 0
            while abs(speed) > 15 {
                let top = -scroll.adjustedContentInset.top
                let bottom = max(top, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
                let y = min(bottom, max(top, scroll.contentOffset.y + speed / 60))
                scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                let set = scroll.contentOffset.y
                if frame == foldAt, let node = root.tree.nodes().filter({ $0.identifier?.hasPrefix("timeline.chapter.fold.") == true })
                    .randomElement(using: &dice), let id = node.identifier, node.label == "Expand" || round % 5 == 0 {
                    if root.tree.press({ $0.identifier == id }) { folds += 1 }
                }
                try await Task.sleep(for: .milliseconds(16))
                if abs(scroll.contentOffset.y - set) > 30 { jumps += 1 }
                if y == top || y == bottom { break }
                speed *= 0.95
                frame += 1
            }
            try await Task.sleep(for: .milliseconds(500))
            let from = sizes.count, tasks = TimelineClipPicture.probeTasks
            try await Task.sleep(for: .milliseconds(250))
            if sizes.count - from > 2 || TimelineClipPicture.probeTasks - tasks > 2 {
                unsettled += 1
                try await Task.sleep(for: .seconds(2))
                say("\(name): UNSETTLED round \(round) at \(scroll.contentOffset.y): \(sizes.count - from) height changes, \(TimelineClipPicture.probeTasks - tasks) reads, last \(sizes.recent)")
            }
        }
        say("\(name): rounds \(round), folds \(folds), unsettled \(unsettled), offset jumps \(jumps), height changes \(sizes.count), reads \(TimelineClipPicture.probeTasks), longest gap \(watch.longestGap), content \(scroll.contentSize)")
    }

    // MARK: Helpers

    private func scrollView(in root: UIView) -> UIScrollView? {
        var found: [UIScrollView] = []
        func visit(_ view: UIView) {
            if let scroll = view as? UIScrollView, !(view is UITextView), scroll.window != nil, scroll.bounds.height > 150 { found.append(scroll) }
            view.subviews.forEach(visit)
        }
        visit(root)
        say("scroll views \(found.map { "\(type(of: $0)) \($0.frame) \($0.contentSize)" })")
        return found.max { $0.contentSize.height < $1.contentSize.height }
    }

    private func wait(_ what: String, _ seconds: Double, _ done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if done() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("never: \(what)")
        throw CancellationError()
    }

    private func say(_ line: String) { print("TLPROBE \(line)") }

    @MainActor
    private final class SizeWatch {
        private(set) var count = 0
        private(set) var recent: [Int] = []
        private var observation: NSKeyValueObservation?
        init(_ scroll: UIScrollView) {
            observation = scroll.observe(\.contentSize, options: [.old, .new]) { [weak self] _, change in
                guard let height = change.newValue?.height, change.oldValue?.height != height else { return }
                MainActor.assumeIsolated { self?.note(height) }
            }
        }
        private func note(_ height: CGFloat) {
            count += 1
            recent = Array((recent + [Int(height)]).suffix(6))
        }
    }
}
