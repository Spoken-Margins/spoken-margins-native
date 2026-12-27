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

    func testProbeReturnOld() async throws { try await returns(old: true) }
    func testProbeReturnNew() async throws { try await returns(old: false) }

    /// Each picture row, left far behind and come back to with only its last `shown` points under the top edge, then left alone.
    private func returns(old: Bool) async throws {
        executionTimeAllowance = 180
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
        let watch = MainThreadResponsivenessWatch(label: "storm \(name)", hangLimit: 25)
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
                scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
                try await Task.sleep(for: .milliseconds(350))
                for node in root.tree.nodes() where node.label == "Expand" && node.identifier?.hasPrefix("timeline.chapter.fold.") == true && pass == 0 {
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
        let started = ContinuousClock.now
        for (label, place) in places.sorted(by: { $0.value.minY < $1.value.minY }) {
            for shown in stride(from: CGFloat(5), through: place.height + 10, by: 18) where ContinuousClock.now - started < .seconds(110) {
                scroll.setContentOffset(CGPoint(x: 0, y: bottom()), animated: false)
                try await Task.sleep(for: .milliseconds(300))
                let height = scroll.contentSize.height
                let target = place.maxY - shown - scroll.adjustedContentInset.top
                let tasks = TimelineClipPicture.probeTasks, from = sizes.count
                scroll.setContentOffset(CGPoint(x: 0, y: target), animated: false)
                try await Task.sleep(for: .milliseconds(900))
                let middle = TimelineClipPicture.probeTasks
                try await Task.sleep(for: .milliseconds(300))
                say("\(name): \(label.prefix(12)) shown \(shown): reads \(TimelineClipPicture.probeTasks - tasks) (late \(TimelineClipPicture.probeTasks - middle)), heights \(Int(height)) \(sizes.count == from ? [] : sizes.recent.suffix(min(6, sizes.count - from))), offset moved \(Int(scroll.contentOffset.y - target))")
            }
        }
        say("\(name): longest gap \(watch.longestGap)")
    }

    func testProbeRowHeightOld() async throws { try await rowHeights(old: true) }
    func testProbeRowHeightNew() async throws { try await rowHeights(old: false) }

    @MainActor private final class Heights { var seen: [CGFloat] = []; var appeared = 0 }

    private func rowHeights(old: Bool) async throws {
        TimelineClipPicture.probeOldRead = old
        defer { TimelineClipPicture.probeOldRead = false }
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
        let entry = TimelineRailEntry(id: table.id, position: 50, rank: 0, provenance: .source, title: "Table", detail: text, action: .sourceText(table))
        let clip = try XCTUnwrap(TimelineRowClip(entry: entry, in: source))
        let heights = Heights()
        let view = ScrollView {
            LazyVStack(spacing: 0) {
                TimelineRailRow(entry: entry, isCurrent: false, isFirst: true, isLast: false, clip: clip, action: {})
                    .onAppear { heights.appeared += 1 }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights.seen.append($0) }
                ForEach(0..<40, id: \.self) { Text("Row \($0)").frame(height: 100) }
            }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 500)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        try await wait("the picture", 20) { (heights.seen.last ?? 0) > 250 }
        let scroll = try XCTUnwrap(self.scrollView(in: window))
        for _ in 0..<3 {
            scroll.setContentOffset(CGPoint(x: 0, y: 3000), animated: false)
            try await Task.sleep(for: .milliseconds(500))
            let appeared = heights.appeared, before = heights.seen.count
            scroll.setContentOffset(.zero, animated: false)
            try await Task.sleep(for: .milliseconds(1000))
            say("row \(old ? "old" : "new"): appeared again \(heights.appeared - appeared), heights since \(heights.seen.suffix(from: before)), all \(heights.seen)")
        }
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
