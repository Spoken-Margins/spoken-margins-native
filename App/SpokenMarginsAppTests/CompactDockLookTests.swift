@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway look for #5803 (never merged): mounts the real player on each pane, prints each screen as base64 PNG chunks
/// (`SMSHOT`) and key frames (`SMNODE`) into the xcodebuild log, so a headless worker can see it through branch-t3. It
/// compiles on main too, where the same run gives the "before" pictures and the list check fails.
@MainActor
final class CompactDockLookTests: XCTestCase {
    private static var automationWasEnabled: Int32?

    override class func setUp() {
        super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override class func tearDown() {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        super.tearDown()
    }

    private static let panes = ["playback.now.button", "playback.timeline.button", "playback.margins.button"]

    func testLook() async throws {
        let shots: [(String, CGSize, DynamicTypeSize, () -> Gate1AppModel, [String])] = [
            ("se-podcast-large", CGSize(width: 375, height: 667), .large, makePodcastModel, Self.panes),
            ("se-podcast-ax5", CGSize(width: 375, height: 667), .accessibility5, makePodcastModel, Self.panes),
            ("17-podcast-large", CGSize(width: 393, height: 852), .large, makePodcastModel, Self.panes),
            ("17-podcast-ax5", CGSize(width: 393, height: 852), .accessibility5, makePodcastModel, Self.panes),
            ("se-article-large", CGSize(width: 375, height: 667), .large, makeArticleModel, ["playback.margins.button"]),
            ("se-article-ax5", CGSize(width: 375, height: 667), .accessibility5, makeArticleModel, ["playback.margins.button"]),
            ("se-land-podcast-large", CGSize(width: 667, height: 375), .large, makePodcastModel,
             ["playback.now.button", "playback.margins.button"]),
        ]
        for (name, size, textSize, build, panes) in shots {
            for pane in panes {
                let mounted = try mount(build(), size: size, textSize: textSize)
                defer { mounted.close() }
                let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                _ = try await tree.waitForNode("\(pane) in \(name)") { $0.identifier == pane }
                if pane != "playback.now.button" { _ = tree.activate { $0.identifier == pane } }
                try await Task.sleep(for: .seconds(2))
                let label = "\(name)-\(pane.split(separator: ".")[1])"
                for node in tree.nodes() {
                    guard let id = node.identifier, Self.interesting.contains(where: { id.hasPrefix($0) }) else { continue }
                    print("SMNODE \(label) \(id) \(Int(node.frame.minX)),\(Int(node.frame.minY)) \(Int(node.frame.width))x\(Int(node.frame.height)) \(node.label ?? "")")
                }
                print("SMNODE \(label) navbarBottom \(Int(Self.navigationBarBottom(in: mounted.window)))")
                printShot(label, window: mounted.window)
            }
        }
    }

    /// Where the band under the compact dock at accessibility5 comes from (branch-t3 on a6a692d: 16 pt on an SE, 28 on a 17).
    func testGapDiag() async throws {
        let cases: [(String, CGSize, DynamicTypeSize, String)] = [
            ("se-large-tl", CGSize(width: 375, height: 667), .large, "playback.timeline.button"),
            ("se-ax3-tl", CGSize(width: 375, height: 667), .accessibility3, "playback.timeline.button"),
            ("se-ax5-tl", CGSize(width: 375, height: 667), .accessibility5, "playback.timeline.button"),
            ("se-ax5-mg", CGSize(width: 375, height: 667), .accessibility5, "playback.margins.button"),
            ("se-ax5-now", CGSize(width: 375, height: 667), .accessibility5, "playback.now.button"),
            ("17-ax5-tl", CGSize(width: 393, height: 852), .accessibility5, "playback.timeline.button"),
        ]
        for (name, size, textSize, pane) in cases {
            let mounted = try mount(makePodcastModel(), size: size, textSize: textSize)
            defer { mounted.close() }
            let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
            _ = try await tree.waitForNode("\(pane) in \(name)") { $0.identifier == pane }
            if pane != "playback.now.button" { _ = tree.activate { $0.identifier == pane } }
            try await Task.sleep(for: .seconds(2))
            let window = mounted.window
            print("SMDIAG \(name) window.safe \(window.safeAreaInsets) host.frame \(window.rootViewController!.view.frame) host.safe \(window.rootViewController!.view.safeAreaInsets)")
            func walk(_ view: UIView, depth: Int) {
                let frame = view.convert(view.bounds, to: window)
                if let scroll = view as? UIScrollView {
                    print("SMDIAG \(name) scroll d\(depth) \(frame) inset \(scroll.contentInset) adjusted \(scroll.adjustedContentInset) safe \(scroll.safeAreaInsets) content \(scroll.contentSize)")
                } else if depth <= 6 {
                    print("SMDIAG \(name) view d\(depth) \(type(of: view)) \(frame) safe \(view.safeAreaInsets)")
                }
                for sub in view.subviews { walk(sub, depth: depth + 1) }
            }
            walk(window, depth: 0)
            for node in tree.nodes() {
                guard let id = node.identifier, id.hasPrefix("playback") else { continue }
                print("SMDIAG \(name) node \(id) \(node.frame)")
            }
        }
    }

    private static let interesting = ["playback.controls", "playback.compact", "playback.paneMenu", "playback.shareMargins",
                                      "playback.play.button", "playback.now.button", "playback.margins.button",
                                      "playback.progress.label", "playback.export.button", "playback.pillLane",
                                      "playback.splitColumn", "playback.interject.button", "playback.findInText"]

    /// The list check of `PlaybackPaneSwitchReachTests` (#5803, Done when 3), written to compile on main as well.
    func testListAboveDockAtAccessibility5() async throws {
        let size = CGSize(width: 375, height: 667)
        for pane in ["playback.margins.button", "playback.timeline.button"] {
            for kind in [("podcast", makePodcastModel), ("article", makeArticleModel)] {
                let place = "\(kind.0) on \(pane), SE, accessibility5"
                let mounted = try mount(kind.1(), size: size, textSize: .accessibility5)
                defer { mounted.close() }
                let tree = MountedTree(window: mounted.window, previousKeyWindow: nil)
                _ = try await tree.waitForNode("the switch in \(place)") { $0.identifier == pane }
                XCTAssertTrue(tree.activate { $0.identifier == pane }, place)
                var problems: [String] = []
                let deadline = ContinuousClock.now + .seconds(10)
                repeat {
                    problems = []
                    let nodes = tree.nodes()
                    if let dock = nodes.first(where: { $0.identifier == "playback.controls" })?.frame {
                        let list = dock.minY - Self.navigationBarBottom(in: mounted.window)
                        if list < 239.5 { problems.append("the list keeps \(list) pt above the dock, under 240") }
                        for id in ["playback.progress.label", "playback.export.button", "playback.home.button"] {
                            if let frame = nodes.first(where: { $0.identifier == id })?.frame, frame.intersects(dock) {
                                problems.append("\(id) is drawn in the dock")
                            }
                        }
                    } else {
                        problems.append("no dock")
                    }
                    if problems.isEmpty { break }
                    try await Task.sleep(for: .milliseconds(50))
                } while ContinuousClock.now < deadline
                for problem in problems { XCTFail("\(place): \(problem)") }
            }
        }
    }

    private func printShot(_ name: String, window: UIWindow) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData() else { return print("SMSHOT \(name) no-data") }
        let text = data.base64EncodedString()
        let chunk = 8000
        let count = (text.count + chunk - 1) / chunk
        var start = text.startIndex
        for index in 0..<count {
            let end = text.index(start, offsetBy: chunk, limitedBy: text.endIndex) ?? text.endIndex
            print("SMSHOT \(name) \(index + 1)/\(count) \(text[start..<end])")
            start = end
        }
    }

    private static func navigationBarBottom(in window: UIWindow) -> CGFloat {
        func find(_ view: UIView) -> UINavigationBar? {
            if let bar = view as? UINavigationBar, !bar.isHidden { return bar }
            for sub in view.subviews { if let bar = find(sub) { return bar } }
            return nil
        }
        guard let bar = find(window) else { return 0 }
        return bar.convert(bar.bounds, to: window).maxY
    }

    private func makeModel() -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("compact-look-\(UUID().uuidString).sqlite")
        return Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
    }

    private func makeArticleModel() -> Gate1AppModel {
        let model = makeModel()
        let text = (1...60).map { "Sentence number \($0) of a long article that keeps going." }.joined(separator: " ")
        model.selectedItem = ItemDetailState(id: "look-article", title: "A long article", text: text).includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.itemTextTTS.rawValue
        snapshot.status = .paused
        snapshot.currentTextStart = text.count / 2
        model.snapshot = snapshot
        return model
    }

    private func makePodcastModel() -> Gate1AppModel {
        let model = makeModel()
        var item = ItemDetailState(id: "look-podcast", title: "An episode", text: "")
        item.isNativeAudio = true
        item.mediaDurationMs = 2_496_000
        model.selectedItem = item.includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.transcriptBackedMedia.rawValue
        snapshot.status = .paused
        snapshot.currentMediaTimeMs = 1_825_000
        snapshot.currentPlaybackDurationMs = 2_496_000
        model.snapshot = snapshot
        return model
    }

    private func mount(_ model: Gate1AppModel, size: CGSize, textSize: DynamicTypeSize) throws -> Mounted {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let sizeClass: UserInterfaceSizeClass = size.width > size.height ? .compact : .regular
        let host = UIHostingController(rootView: AnyView(
            // The Timeline pane reads the sharing coordinator, as the app's root provides it (#5803).
            PlaybackScreen().environmentObject(model).environmentObject(Build23SharingCoordinator(model: model))
                .environment(\.dynamicTypeSize, textSize)
                .environment(\.verticalSizeClass, sizeClass)))
        host.traitOverrides.verticalSizeClass = sizeClass == .compact ? UIUserInterfaceSizeClass.compact : .regular
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return Mounted(window: window, previousKeyWindow: previousKeyWindow)
    }

    private struct Mounted {
        let window: UIWindow
        let previousKeyWindow: UIWindow?

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }
    }
}
