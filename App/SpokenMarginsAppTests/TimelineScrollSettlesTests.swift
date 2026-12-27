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

    func testProbeOld1() async throws { try await rounds(old: true) }
    func testProbeOld2() async throws { try await rounds(old: true) }
    func testProbeOld3() async throws { try await rounds(old: true) }
    func testProbeOld4() async throws { try await rounds(old: true) }
    func testProbeOld5() async throws { try await rounds(old: true) }
    func testProbeNew1() async throws { try await rounds(old: false) }
    func testProbeNew2() async throws { try await rounds(old: false) }
    func testProbeNew3() async throws { try await rounds(old: false) }
    func testProbeNew4() async throws { try await rounds(old: false) }
    func testProbeNew5() async throws { try await rounds(old: false) }

    private func rounds(old: Bool) async throws {
        executionTimeAllowance = 180
        let started = ContinuousClock.now
        var done = 0
        while ContinuousClock.now - started < .seconds(100) { try await returns(old: old); done += 1; say("\(old ? "old" : "new"): \(done) rounds without a freeze") }
    }

    /// Each picture row, left far behind and come back to with only its last `shown` points under the top edge, then left alone.
    private func returns(old: Bool) async throws {
        TimelineClipPicture.probeOldRead = old
        defer { TimelineClipPicture.probeOldRead = false }
        let name = old ? "return old" : "return new"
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
        let watch = MainThreadResponsivenessWatch(label: "storm \(name)", hangLimit: 12)
        defer { watch.finish() }
        try await wait("timeline tab", 20) { root.tree.press { $0.identifier == "playback.timeline.button" } }
        try await wait("rail", 20) { root.tree.nodes().contains { $0.identifier?.hasPrefix("timeline.chapter.fold.") == true } }
        let scroll = try XCTUnwrap(self.scrollView(in: root.tree.window))
        let sizes = SizeWatch(scroll)
        func bottom() -> CGFloat { scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height }
        // Open every chapter, then find the picture rows' places, going down.
        var places: [String: CGRect] = [:]
        for pass in 0..<2 {
            var y = -scroll.adjustedContentInset.top
            while true {
                say("\(name): pass \(pass) to \(y), content \(scroll.contentSize.height), reads \(TimelineClipPicture.probeTasks)")
                scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                try await Task.sleep(for: .milliseconds(350))
                for node in root.tree.nodes() where node.label == "Expand" && node.identifier?.hasPrefix("timeline.chapter.fold.") == true && pass == 0 {
                    say("\(name): opening \(node.identifier?.suffix(24) ?? "") at \(scroll.contentOffset.y)")
                    _ = root.tree.press { $0.identifier == node.identifier }
                    try await Task.sleep(for: .milliseconds(350))
                }
                if pass == 1 {
                    for node in root.tree.nodes() where node.label?.contains("clip of") == true && node.frame.height > 180 {
                        places[node.label ?? ""] = node.frame.offsetBy(dx: 0, dy: scroll.contentOffset.y)
                    }
                }
                if y >= bottom() - 1 { break }
                y = min(bottom(), y + 300)
            }
        }
        say("\(name): pictures \(places.map { "\($0.key.prefix(30)) \($0.value.minY)-\($0.value.maxY)" }), content \(scroll.contentSize)")
        say("\(name): longest gap \(watch.longestGap)")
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
