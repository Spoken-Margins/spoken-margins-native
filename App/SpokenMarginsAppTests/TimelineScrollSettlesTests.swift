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

    // MARK: The real paper in the real player

    func testProbeRealPaperSweep() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let url = try XCTUnwrap(FirstRunSamplePaper.bundledURL)
        model.beginObsidianMarkdownImport(urls: [url], securityScopedURLs: [], openImportedItemWhenFinished: true)
        try await wait("import", 60) { model.selectedItem.title.lowercased().contains("ten simple rules") && !model.isImportingSources }
        let item = model.selectedItem
        say("item \(item.id) entries \(item.timelineSource.entries.map { "\($0.role):\($0.floatId ?? "-")" }) figures \(item.timelineSource.figures.count) chapters \(item.chapters.count)")
        let clips = model.pdfClipStore()
        say("clips \(String(describing: clips?.available(forItem: item.id)))")

        let root = try RootMount(model: model)
        defer { root.close() }
        try await wait("item page", 20) { model.screen == .item }
        _ = model.startItem(id: item.id)
        model.openPlayback()
        try await wait("player", 20) { model.screen == .playback }
        try await Task.sleep(for: .seconds(1))
        model.pause()
        let watch = MainThreadResponsivenessWatch(label: "real paper timeline", hangLimit: 20)
        defer { watch.finish() }
        try await wait("timeline tab", 20) { root.tree.press { $0.identifier == "playback.timeline.button" } }
        try await wait("rail", 20) { root.tree.nodes().contains { $0.identifier?.hasPrefix("timeline.chapter.fold.") == true } }
        try await Task.sleep(for: .seconds(1))
        let scroll = try XCTUnwrap(self.scrollView(in: root.tree.window))
        let sizes = SizeWatch(scroll)
        say("scroll \(scroll.frame) content \(scroll.contentSize) insets \(scroll.adjustedContentInset)")

        // Open folded chapters as they come on screen, going down, as the desk did.
        var opened = Set<String>()
        for _ in 0..<40 {
            for node in root.tree.nodes() {
                guard let id = node.identifier, id.hasPrefix("timeline.chapter.fold."), node.label == TimelineRowLines.foldLabel(isFolded: true),
                      !opened.contains(id) else { continue }
                opened.insert(id)
                let ok = root.tree.press { $0.identifier == id }
                say("open \(id) label \(node.label ?? "") -> \(ok) at \(scroll.contentOffset.y)")
                try await Task.sleep(for: .milliseconds(400))
            }
            let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            if scroll.contentOffset.y >= bottom - 1 { break }
            scroll.setContentOffset(CGPoint(x: 0, y: min(bottom, scroll.contentOffset.y + 250)), animated: true)
            try await Task.sleep(for: .milliseconds(600))
        }
        say("opened \(opened.count), content \(scroll.contentSize)")
        try await sweep(scroll, sizes, name: "real up", step: -7)
        try await sweep(scroll, sizes, name: "real down", step: 7)
        for round in 0..<6 {
            for y in [0.0, 1.0] {
                let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
                scroll.setContentOffset(CGPoint(x: 0, y: y * bottom), animated: true)
                try await Task.sleep(for: .milliseconds(500))
            }
            say("fling \(round) changes \(sizes.count) content \(scroll.contentSize)")
        }
        say("longest gap \(watch.longestGap)")
    }

    // MARK: One picture row in the rail alone

    func testProbePictureRowSweep() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "timeline-scroll-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: base) }
        let text = "Group | Mean"
        let document = StructuredDocument(
            extraction: .init(engine: "test", version: 2, sourceSHA256: nil, pageCount: 1, textSHA256: nil),
            text: text, segments: [.init(id: "s1", role: .table, range: .init(start: 0, length: text.count), pageIndex: 0, floatId: "float-p1-1")],
            markers: [],
            floats: [.init(id: "float-p1-1", kind: .table, label: "Table 1", pageIndex: 0,
                           bounds: PDFNormalizedRect(x: 0.1, y: 0.1, width: 0.5, height: 0.2), captionSegmentId: nil, textSegmentId: "s1")])
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 700), format: format).jpegData(withCompressionQuality: 0.8) {
            UIColor.orange.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 900, height: 700))
        }
        let store = PDFClipStore(directory: base.appending(path: "PDFClips", directoryHint: .isDirectory))
        try store.replaceClips(["float-p1-1": jpeg], forItem: "item-1", document: document)
        let source = TimelineClipSource(store: store, itemId: "item-1", available: store.available(forItem: "item-1"))
        let table = try XCTUnwrap(TimelineSourceContent(text: text, document: document).entries.first)
        func plain(_ n: Int) -> TimelineRailEntry {
            TimelineRailEntry(id: "plain-\(n)", position: n, rank: 0, provenance: .source, title: "Row \(n)", detail: "words", action: .beginning)
        }
        let entries = (0..<12).map(plain)
            + [TimelineRailEntry(id: table.id, position: 50, rank: 0, provenance: .source, title: "Table", detail: text, action: .sourceText(table))]
            + (12..<30).map(plain)
        let view = ScrollView {
            VStack {
                PlaybackTimelineListView(entries: entries, currentIDs: [], perform: { _ in }, details: { _ in EmptyView() })
            }
        }.environment(\.timelineClips, source)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 500)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        let watch = MainThreadResponsivenessWatch(label: "one picture row", hangLimit: 20)
        defer { watch.finish() }
        try await Task.sleep(for: .seconds(1))
        let scroll = try XCTUnwrap(self.scrollView(in: window))
        let sizes = SizeWatch(scroll)
        try await sweep(scroll, sizes, name: "one down", step: 10)
        try await sweep(scroll, sizes, name: "one up", step: -10)
        say("one longest gap \(watch.longestGap)")
    }

    // MARK: Helpers

    /// Stops at every `step` points and counts how often the list's height still changes once it has had time to rest.
    private func sweep(_ scroll: UIScrollView, _ sizes: SizeWatch, name: String, step: CGFloat) async throws {
        var bad = 0
        func bottom() -> CGFloat { scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height }
        var y = step > 0 ? -scroll.adjustedContentInset.top : bottom()
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        try await Task.sleep(for: .milliseconds(500))
        while step > 0 ? y <= bottom() : y >= -scroll.adjustedContentInset.top {
            scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            try await Task.sleep(for: .milliseconds(150))
            let before = sizes.count
            try await Task.sleep(for: .milliseconds(150))
            if sizes.count - before > 2 {
                bad += 1
                let from = sizes.count
                try await Task.sleep(for: .seconds(2))
                say("\(name): UNSETTLED at \(y): \(sizes.count - from) height changes in 2 s, last \(sizes.recent), offset \(scroll.contentOffset.y)")
                if bad > 25 { break }
            }
            y += step
        }
        say("\(name): done, \(bad) unsettled stops, \(sizes.count) changes in all, content \(scroll.contentSize), last \(sizes.recent)")
    }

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
