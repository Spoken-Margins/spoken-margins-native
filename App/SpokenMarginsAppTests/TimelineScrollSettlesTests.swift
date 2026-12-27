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

    func testProbeBase1() async throws {
        
        try await freezeRounds("Base")
    }
    func testProbeBase2() async throws {
        
        try await freezeRounds("Base")
    }
    func testProbeNoAnimation1() async throws {
        TimelineProbe.animates = false
        try await freezeRounds("NoAnimation")
    }
    func testProbeNoAnimation2() async throws {
        TimelineProbe.animates = false
        try await freezeRounds("NoAnimation")
    }
    func testProbeNoPictures1() async throws {
        TimelineProbe.pictures = false
        try await freezeRounds("NoPictures")
    }
    func testProbeNoPictures2() async throws {
        TimelineProbe.pictures = false
        try await freezeRounds("NoPictures")
    }
    func testProbeReserved1() async throws {
        TimelineProbe.reserves = true
        try await freezeRounds("Reserved")
    }
    func testProbeReserved2() async throws {
        TimelineProbe.reserves = true
        try await freezeRounds("Reserved")
    }
    func testProbeFlat1() async throws {
        TimelineProbe.flat = true
        try await freezeRounds("Flat")
    }
    func testProbeFlat2() async throws {
        TimelineProbe.flat = true
        try await freezeRounds("Flat")
    }
    func testProbePlainStack() async throws {
        TimelineProbe.plainStack = true
        try await freezeRounds("PlainStack")
    }

    private func freezeRounds(_ name: String) async throws {
        executionTimeAllowance = 180
        defer {
            TimelineProbe.animates = true; TimelineProbe.pictures = true; TimelineProbe.reserves = false
            TimelineProbe.flat = false; TimelineProbe.plainStack = false
        }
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
        let watch = MainThreadResponsivenessWatch(label: "FREEZE \(name)", hangLimit: 9)
        defer { watch.finish() }
        // What the layout was asked while frozen, before the watch stops the process.
        let pulse = Pulse()
        let stop = Pulse()
        Thread.detachNewThread {
            var dumped = false
            while !stop.beaten {
                DispatchQueue.main.async { pulse.beat() }
                Thread.sleep(forTimeInterval: 0.2)
                if pulse.age > 5, !dumped {
                    dumped = true
                    print("TLPROBE RING \(name)\n" + TimelineProbe.shared.dump() + "\nTLPROBE RING END")
                    fflush(stdout)
                }
            }
        }
        defer { stop.end() }
        var dice = SystemRandomNumberGenerator()
        let started = ContinuousClock.now
        var round = 0
        while ContinuousClock.now - started < .seconds(105) {
            round += 1
            try await wait("now tab", 20) { root.tree.press { $0.identifier == "playback.now.button" } }
            try await Task.sleep(for: .milliseconds(300))
            try await wait("timeline tab", 20) { root.tree.press { $0.identifier == "playback.timeline.button" } }
            try await wait("rail", 20) { root.tree.nodes().contains { $0.identifier?.hasPrefix("timeline.chapter.fold.") == true } }
            try await Task.sleep(for: .milliseconds(300))
            let scroll = try XCTUnwrap(self.scrollView(in: root.tree.window))
            let pause = Int.random(in: 150...450, using: &dice)
            for y in [-scroll.adjustedContentInset.top, 184, 484, 784, 1084] {
                scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                try await Task.sleep(for: .milliseconds(pause))
                if y < 400 {
                    for node in root.tree.nodes() where node.label == "Expand" && node.identifier?.hasPrefix("timeline.chapter.fold.") == true {
                        _ = root.tree.press { $0.identifier == node.identifier }
                        try await Task.sleep(for: .milliseconds(pause))
                    }
                }
                say("\(name) round \(round) pause \(pause): at \(y), content \(scroll.contentSize.height)")
            }
        }
        say("\(name): \(round) ROUNDS WITHOUT A FREEZE, longest gap \(watch.longestGap)")
    }

    private final class Pulse: @unchecked Sendable {
        private let lock = NSLock()
        private var last = Date()
        private var over = false
        func beat() { lock.withLock { last = Date() } }
        func end() { lock.withLock { over = true } }
        var beaten: Bool { lock.withLock { over } }
        var age: TimeInterval { lock.withLock { Date().timeIntervalSince(last) } }
    }

    // MARK: Helpers

    private func scrollView(in root: UIView) -> UIScrollView? {
        var found: [UIScrollView] = []
        func visit(_ view: UIView) {
            if let scroll = view as? UIScrollView, !(view is UITextView), scroll.window != nil, scroll.bounds.height > 150 { found.append(scroll) }
            view.subviews.forEach(visit)
        }
        visit(root)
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

    private func say(_ line: String) { print("TLPROBE \(Int(Date().timeIntervalSince1970) % 10000) \(line)"); fflush(stdout) }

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
