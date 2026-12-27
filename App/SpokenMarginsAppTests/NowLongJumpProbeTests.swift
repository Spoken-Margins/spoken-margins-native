@testable import SessionKit
@testable import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// PROBE (#7055), removed before any PR: after a long jump, is the playing sentence on screen, and if not, what is?
/// `settled` waits for each scroll to rest before the next jump, `quick` jumps about 0.3 s after the row was drawn, and
/// `hand` moves the page in code first, as #7044's test did. Nothing fails here: misses are printed as `NOWJUMP`.
@MainActor
final class NowLongJumpProbeTests: XCTestCase {
    private var automationWas: Int32?

    override func setUp() async throws {
        automationWas = AccessibilityAutomation.enable()
        SpokenMarginsTerms.recordAcceptance()
    }

    override func tearDown() async throws {
        if let automationWas { AccessibilityAutomation.set(automationWas) }
    }

    func testHandA() async throws { try await probe(.oneScene, .large, .hand) }
    func testHandB() async throws { try await probe(.oneScene, .large, .hand) }
    func testHandC() async throws { try await probe(.oneScene, .large, .hand) }
    func testHandPaperLargest() async throws { try await probe(.paper, .accessibilityExtraExtraExtraLarge, .hand) }
    func testQuickA() async throws { try await probe(.oneScene, .large, .quick) }
    func testQuickB() async throws { try await probe(.oneScene, .large, .quick) }
    func testQuickC() async throws { try await probe(.oneScene, .large, .quick) }
    func testQuickPaperLargest() async throws { try await probe(.paper, .accessibilityExtraExtraExtraLarge, .quick) }
    func testSettledA() async throws { try await probe(.oneScene, .large, .settled) }
    func testSettledB() async throws { try await probe(.oneScene, .large, .settled) }

    private enum Source: String { case paper, oneScene, essay }
    private enum Mode: String { case hand, quick, settled }

    private func probe(_ source: Source, _ size: UIContentSizeCategory, _ mode: Mode) async throws {
        executionTimeAllowance = 280
        let name = "\(mode.rawValue) \(source.rawValue)"
        let started = ContinuousClock.now
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let folder = FileManager.default.temporaryDirectory.appending(path: "now-probe-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url: URL
        let title: String
        if source == .paper {
            url = try XCTUnwrap(FirstRunSamplePaper.bundledURL)
            title = "ten simple rules"
        } else {
            title = "now probe article"
            url = folder.appending(path: "Now probe article.md")
            try Self.article(oneScene: source == .oneScene).write(to: url, atomically: true, encoding: .utf8)
        }
        model.beginObsidianMarkdownImport(urls: [url], securityScopedURLs: [], openImportedItemWhenFinished: true)
        try await wait("the item was imported", 60) { model.selectedItem.title.lowercased().contains(title) && !model.isImportingSources }
        _ = model.startItem(id: model.selectedItem.id)
        model.openPlayback()
        try await wait("the player opened", 20) { model.screen == .playback }
        model.pause()
        let item = model.selectedItem
        if source == .paper {
            try await wait("the paper's pictures were saved", 60) { model.pdfClipStore()?.available(forItem: item.id) != PDFClipStore.Available.none }
        }

        // The scenes, from the same rules the screen uses.
        var state = PlaybackNowSceneState(text: item.text, chapters: item.chapters)
        var scenes: [[Int]] = []
        for start in item.chapters.isEmpty ? [0] : item.chapters.map(\.startChar) {
            state.move(offset: start, byListenerControl: true)
            let ids = state.shownScene.sentences.map(\.id)
            if !ids.isEmpty, scenes.last != ids { scenes.append(ids) }
        }
        let sizes = scenes.map(\.count)
        let ids = try XCTUnwrap(scenes.max { $0.count < $1.count })
        print("NOWJUMP START \(name) scenes \(sizes)")
        let first = ids[0], middle = ids[ids.count / 2], last = ids[ids.count - 1], third = ids[ids.count / 3]
        var rounds = 0, jumps = 0, misses = 0, late = 0, pictures = 0
        while ContinuousClock.now - started < .seconds(175), rounds < 200 {
            if rounds % 2 == 1 { XCTAssertTrue(model.seekText(toCharOffset: middle)) }
            NowSceneRowCounter.reset()
            let root = try RootMount(model: model)
            defer { root.close() }
            root.tree.window.traitOverrides.preferredContentSizeCategory = size
            try await wait("round \(rounds + 1): Now's rows", 20) { !NowSceneRowCounter.sentences.isEmpty }
            func scroll() -> UIScrollView? { Self.tallestScrollView(in: root.tree.window) }
            func place() -> String {
                guard let scroll = scroll() else { return "no scroll view" }
                return "y \(Int(scroll.contentOffset.y)) of \(Int(scroll.contentSize.height)) window \(Int(scroll.bounds.height)) inset \(Int(scroll.adjustedContentInset.top))/\(Int(scroll.adjustedContentInset.bottom))"
            }
            /// The sentence rows in the tree with their frames, and whether `target` is inside the page's scroll view.
            func rows() -> [(id: Int, top: Int, bottom: Int, lit: Bool)] {
                let window = root.tree.window
                return root.tree.nodes().compactMap { node in
                    guard let id = node.identifier, id.hasPrefix("playback.now.passage.sentence."),
                          let number = Int(id.dropFirst("playback.now.passage.sentence.".count)) else { return nil }
                    let frame = window.convert(node.frame, from: window.screen.coordinateSpace)
                    return (number, Int(frame.minY), Int(frame.maxY), node.traits.contains(.selected))
                }
            }
            func isOnScreen(_ target: Int) -> Bool {
                guard let scroll = scroll() else { return false }
                let page = scroll.convert(scroll.bounds, to: root.tree.window)
                let top = Int(page.minY + scroll.adjustedContentInset.top), bottom = Int(page.maxY - scroll.adjustedContentInset.bottom)
                return rows().contains { $0.id == target && $0.lit && min($0.bottom, bottom) - max($0.top, top) > 8 }
            }
            for (step, target) in [first, middle, last, third, first, last, third, last, third].enumerated() {
                let before = place()
                NowSceneRowCounter.reset()
                XCTAssertTrue(model.seekText(toCharOffset: target))
                let jumped = ContinuousClock.now
                var trail: [String] = []
                while ContinuousClock.now - jumped < .seconds(3), !NowSceneRowCounter.sentences.contains(target) {
                    try await Task.sleep(for: .milliseconds(30))
                    if trail.count < 40 { trail.append("\(Int(scroll()?.contentOffset.y ?? -1))") }
                }
                jumps += 1
                switch mode {
                case .hand:
                    for move in [CGFloat(260), 300, -420] {
                        guard let scroll = scroll() else { break }
                        let top = -scroll.adjustedContentInset.top
                        let bottom = max(top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
                        if NowSceneRowCounter.sentences.contains(target) {
                            scroll.setContentOffset(CGPoint(x: 0, y: min(bottom, max(top, scroll.contentOffset.y + move))), animated: false)
                        }
                        try await Task.sleep(for: .milliseconds(110))
                    }
                case .quick:
                    try await Task.sleep(for: .milliseconds(330))
                case .settled:
                    var steady = 0, y = CGFloat.nan
                    let limit = ContinuousClock.now + .seconds(5)
                    while steady < 8, ContinuousClock.now < limit {
                        try await Task.sleep(for: .milliseconds(30))
                        let now = scroll()?.contentOffset.y ?? 0
                        steady = now == y ? steady + 1 : 0
                        y = now
                    }
                }
                // Moved by hand, the row is judged by whether it was ever drawn; otherwise by where it is.
                let drawn = NowSceneRowCounter.sentences.contains(target)
                if mode == .hand ? drawn : isOnScreen(target) { continue }
                if mode != .hand {
                    var landed = false
                    let limit = ContinuousClock.now + .seconds(3)
                    while !landed, ContinuousClock.now < limit {
                        try await Task.sleep(for: .milliseconds(100))
                        landed = isOnScreen(target)
                    }
                    if landed { late += 1; continue }
                }
                misses += 1
                let seen = rows()
                print("NOWJUMP MISS \(name) round \(rounds + 1) step \(step) target \(target) index \(ids.firstIndex(of: target) ?? -1) drawn \(drawn) before [\(before)] trail \(trail.joined(separator: ",")) now [\(place())] rows \(seen.map { "\($0.id):\($0.top)-\($0.bottom)\($0.lit ? "*" : "")" }.joined(separator: " ")) bodies \(NowSceneRowCounter.sentences.sorted()) back \(root.tree.nodes().contains { $0.identifier == "playback.now.passage.back" })")
                if pictures < 2 {
                    pictures += 1
                    let window = root.tree.window
                    let format = UIGraphicsImageRendererFormat()
                    format.scale = 0.75
                    let picture = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                        window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
                    }
                    print("NOWJUMP PICTURE \(name) \(misses) \(picture.jpegData(compressionQuality: 0.4)?.base64EncodedString() ?? "")")
                }
                try await Task.sleep(for: .seconds(4))
                print("NOWJUMP LATER \(name) on screen \(isOnScreen(target)) [\(place())]")
                // Playback going on to the next sentence: does the scene put itself right?
                if let index = ids.firstIndex(of: target), index + 1 < ids.count {
                    XCTAssertTrue(model.seekText(toCharOffset: ids[index + 1]))
                    try await Task.sleep(for: .seconds(2))
                    print("NOWJUMP NEXT \(name) on screen \(isOnScreen(ids[index + 1])) [\(place())]")
                }
                fflush(stdout)
            }
            rounds += 1
            if rounds % 5 == 0 { print("NOWJUMP \(name) rounds \(rounds) jumps \(jumps) misses \(misses) late \(late)"); fflush(stdout) }
        }
        print("NOWJUMP DONE \(name) \(size.rawValue) rounds \(rounds) jumps \(jumps) misses \(misses) late \(late)")
        XCTAssertGreaterThan(jumps, 0)
    }

    /// The repository's long essay fixture. As one scene, its headings go and its sentences are joined into very uneven
    /// lengths, from two words to several hundred characters, so the row heights differ as much as they can.
    private static func article(oneScene: Bool) -> String {
        let essay = NowProbeEssay.text
        guard oneScene else { return essay }
        let sentences = essay.components(separatedBy: "\n").filter { !$0.hasPrefix("#") && !$0.isEmpty }
            .joined(separator: " ").components(separatedBy: ". ")
        var out: [String] = [], next = 0
        let runs = [1, 5, 1, 1, 7, 2, 1, 3]
        for paragraph in 0..<220 {
            let run = runs[paragraph % runs.count]
            guard next + run < sentences.count else { break }
            out.append(sentences[next..<(next + run)].joined(separator: ", and ") + ".")
            if paragraph % 3 == 0 { out.append("So it goes.") }
            next += run
        }
        return out.joined(separator: "\n\n")
    }

    private static func tallestScrollView(in root: UIView) -> UIScrollView? {
        var found: [UIScrollView] = []
        func visit(_ view: UIView) {
            if let scroll = view as? UIScrollView, !(view is UITextView), scroll.bounds.height > 80, scroll.contentSize.height > 80 { found.append(scroll) }
            view.subviews.forEach(visit)
        }
        visit(root)
        return found.max { $0.contentSize.height < $1.contentSize.height }
    }

    private func wait(_ what: String, _ seconds: Double, _ done: @MainActor () -> Bool) async throws {
        var met = false
        try await pollUntil(timeout: .seconds(seconds), pollEvery: .milliseconds(30)) {
            met = done()
            return met
        }
        if met { return }
        XCTFail("never: \(what)")
        throw CancellationError()
    }
}
