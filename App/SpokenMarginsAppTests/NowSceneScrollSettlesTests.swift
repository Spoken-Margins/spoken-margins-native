@testable import SessionKit
@testable import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// PROBE (#7044), removed before any PR: can the Now scene's lazy rows freeze the app as the Timeline's did (#6988)?
/// Each round is a new screen of the real player on a really imported item. The lit sentence is moved to the start,
/// middle and end of a scene (following scrolls there with its animation) while the page is also moved by hand.
/// Every test stops itself at a time limit and prints its rounds as `NOWPROBE`.
@MainActor
final class NowSceneScrollSettlesTests: XCTestCase {
    private var automationWas: Int32?

    override func setUp() async throws {
        automationWas = AccessibilityAutomation.enable()
        SpokenMarginsTerms.recordAcceptance()
    }

    override func tearDown() async throws {
        if let automationWas { AccessibilityAutomation.set(automationWas) }
    }

    func testPaperA() async throws { try await probe(.paper, .large) }
    func testPaperLargestText() async throws { try await probe(.paper, .accessibilityExtraExtraExtraLarge) }
    func testOneSceneA() async throws { try await probe(.oneScene, .large) }
    func testOneSceneB() async throws { try await probe(.oneScene, .large) }
    func testOneSceneC() async throws { try await probe(.oneScene, .large) }
    func testOneSceneD() async throws { try await probe(.oneScene, .large) }
    func testOneSceneLargestText() async throws { try await probe(.oneScene, .accessibilityExtraExtraExtraLarge) }
    func testEssay() async throws { try await probe(.essay, .large) }

    private enum Source: String { case paper, oneScene, essay }

    private func probe(_ source: Source, _ size: UIContentSizeCategory) async throws {
        executionTimeAllowance = 240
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
        print("NOWPROBE \(source.rawValue) \(size.rawValue) scenes \(sizes) characters \(item.text.count)")
        XCTAssertFalse(scenes.isEmpty)
        let longest = try XCTUnwrap(scenes.indices.max { sizes[$0] < sizes[$1] })

        NowClipCardCounter.reset()
        let watch = MainThreadResponsivenessWatch(label: "Now, \(source.rawValue)", hangLimit: 12)
        defer { watch.finish() }
        var rounds = 0, stops = 0, travelled: CGFloat = 0
        while ContinuousClock.now - started < .seconds(130), rounds < 60 {
            // Two more scenes each round, and always the longest.
            let picked = Set([longest, (rounds * 2) % scenes.count, (rounds * 2 + 1) % scenes.count]).sorted()
            // Opens where the last round ended on even rounds, at the picked scene's middle on odd ones.
            if rounds % 2 == 1 { XCTAssertTrue(model.seekText(toCharOffset: scenes[picked[0]][sizes[picked[0]] / 2])) }
            NowSceneRowCounter.reset()
            let root = try RootMount(model: model)
            defer { root.close() }
            root.tree.window.traitOverrides.preferredContentSizeCategory = size
            try await wait("round \(rounds + 1): Now's rows", 20) { !NowSceneRowCounter.sentences.isEmpty }
            var scroll = UIScrollView()
            // Looked up again at each stop: the page's scroll view can arrive after its first rows, and can be replaced.
            func find(_ step: String) async throws {
                try await wait("round \(rounds + 1): the page's scroll view, \(step)", 20) {
                    guard let found = Self.tallestScrollView(in: root.tree.window) else { return false }
                    scroll = found
                    return true
                }
            }
            try await find("on opening")
            for index in picked {
                let ids = scenes[index]
                for target in [ids[0], ids[ids.count / 2], ids[ids.count - 1], ids[ids.count / 3], ids[0]] {
                    XCTAssertTrue(model.seekText(toCharOffset: target), "round \(rounds + 1): the seek to \(target)")
                    try await wait("round \(rounds + 1): the lit row \(target) of \(source.rawValue)", 15) {
                        NowSceneRowCounter.sentences.contains(target)
                    }
                    try await find("at \(target)")
                    // By hand while the following scroll may still run, then on after it.
                    for step in [CGFloat(260), 300, -420] {
                        let top = -scroll.adjustedContentInset.top
                        let bottom = max(top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
                        let y = min(bottom, max(top, scroll.contentOffset.y + step))
                        travelled += abs(y - scroll.contentOffset.y)
                        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                        try await Task.sleep(for: .milliseconds(110))
                    }
                    stops += 1
                }
            }
            // The longest scene end to end and back by hand, no seek.
            for down in [true, false] {
                for _ in 0..<12 {
                    let top = -scroll.adjustedContentInset.top
                    let bottom = max(top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)
                    let step = max(300, (bottom - top) / 12)
                    scroll.setContentOffset(CGPoint(x: 0, y: min(bottom, max(top, scroll.contentOffset.y + (down ? step : -step)))), animated: false)
                    try await Task.sleep(for: .milliseconds(60))
                }
            }
            rounds += 1
            print("NOWPROBE \(source.rawValue) \(size.rawValue) round \(rounds) stops \(stops) rows \(NowSceneRowCounter.sentences.count) height \(Int(scroll.contentSize.height)) cards \(NowClipCardCounter.floatIds.count) gap \(String(format: "%.2f", watch.longestGap))")
            fflush(stdout)
        }
        print("NOWPROBE DONE \(source.rawValue) \(size.rawValue) rounds \(rounds) stops \(stops) travelled \(Int(travelled)) cards \(NowClipCardCounter.floatIds) longest gap \(String(format: "%.2f", watch.longestGap))")
        XCTAssertGreaterThan(rounds, 0)
        XCTAssertGreaterThan(travelled, 1_000, "the page moved")
        if source == .paper { XCTAssertFalse(NowClipCardCounter.floatIds.isEmpty, "a picture card was drawn") }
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
