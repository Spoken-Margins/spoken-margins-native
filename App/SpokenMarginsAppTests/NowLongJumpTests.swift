@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// After a long jump in a long scene, the playing sentence is on screen (#7055).
///
/// The scene builds only the rows near the screen, so a scroll to a far row aims at a guess of where it is, and it could
/// come to rest thousands of points away with nothing to bring the sentence back until the next one was read. A hosted
/// run on the real player missed about one jump in ten. Each round is a new screen, because the guesses are at their
/// worst before any row has been built.
@MainActor
final class NowLongJumpTests: XCTestCase {
    private var automationWas: Int32?

    override func setUp() async throws {
        automationWas = AccessibilityAutomation.enable()
        SpokenMarginsTerms.recordAcceptance()
    }

    override func tearDown() async throws {
        if let automationWas { AccessibilityAutomation.set(automationWas) }
    }

    func testAfterALongJumpThePlayingSentenceIsOnScreen() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "now-long-jump-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "Long jump article.md")
        try Self.article.write(to: url, atomically: true, encoding: .utf8)
        model.beginObsidianMarkdownImport(urls: [url], securityScopedURLs: [], openImportedItemWhenFinished: true)
        try await wait("the article was imported") {
            model.selectedItem.title.lowercased().contains("long jump article") && !model.isImportingSources
        }
        _ = model.startItem(id: model.selectedItem.id)
        model.openPlayback()
        try await wait("the player opened") { model.screen == .playback }
        model.pause()

        let state = {
            var state = PlaybackNowSceneState(text: model.selectedItem.text, chapters: model.selectedItem.chapters)
            state.move(offset: 0, byListenerControl: true)
            return state
        }()
        let ids = state.shownScene.sentences.map(\.id)
        XCTAssertGreaterThan(ids.count, 300, "the article is one long scene")
        let stops = [ids[ids.count / 2], ids[ids.count - 1], ids[ids.count / 3], ids[0]]

        for round in 1...8 {
            let root = try RootMount(model: model)
            defer { root.close() }
            try await wait("round \(round): the opening sentence") { Self.isOnScreen(ids[0], in: root.tree) }
            for target in stops {
                XCTAssertTrue(model.seekText(toCharOffset: target))
                var steady = 0
                try await wait("round \(round): sentence \(target) on screen, at rest") {
                    steady = Self.isOnScreen(target, in: root.tree) ? steady + 1 : 0
                    return steady == 3
                }
            }
        }
    }

    /// Whether the sentence is lit and at least half of its row shows between the top bar and the dock.
    private static func isOnScreen(_ sentence: Int, in tree: MountedTree) -> Bool {
        let window = tree.window
        guard let scroll = tallestScrollView(in: window),
              let row = tree.nodes().first(where: { $0.identifier == "playback.now.passage.sentence.\(sentence)" }),
              row.traits.contains(.selected) else { return false }
        let frame = window.convert(row.frame, from: window.screen.coordinateSpace)
        let page = scroll.convert(scroll.bounds, to: window).inset(by: scroll.adjustedContentInset)
        return min(frame.maxY, page.maxY) - max(frame.minY, page.minY) >= min(frame.height, page.height) / 2
    }

    private static func tallestScrollView(in root: UIView) -> UIScrollView? {
        var tallest: UIScrollView?
        func visit(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.contentSize.height > (tallest?.contentSize.height ?? 0) { tallest = scroll }
            view.subviews.forEach(visit)
        }
        visit(root)
        return tallest
    }

    /// Sentences of very uneven length, from three words to several lines, so a row's guessed height is often wrong.
    private static let article: String = {
        let clauses = [
            "the estimate leaves out what nobody measured", "a longer trend points the other way", "the second survey asked fewer people",
            "its authors changed their minds a year later", "the cost of the hardware fell faster than anyone planned for",
            "most of the gain came from the first few months", "a careful reader will want to see the table",
        ]
        let runs = [1, 5, 1, 1, 7, 2, 1, 3]
        return (0..<300).map { index in
            let run = runs[index % runs.count]
            let sentence = "Finding \(index) says " + (0..<run).map { clauses[(index + $0) % clauses.count] }.joined(separator: ", and ") + "."
            return index % 3 == 0 ? sentence + "\n\nSo it goes." : sentence
        }.joined(separator: "\n\n")
    }()

    private func wait(_ what: String, _ done: @MainActor () -> Bool) async throws {
        let ceiling = SuspendingClock.now + .seconds(20)
        while SuspendingClock.now < ceiling {
            if done() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("never: \(what)")
        throw NeverHappened()
    }

    private struct NeverHappened: Error {}
}
