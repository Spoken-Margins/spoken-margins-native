@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// THROWAWAY probe for #7139: is the sideways player's "controls off screen" its slide-in animation held at the first
/// frame, and can a stalled main thread leave it there? Prints `#7139` lines. Never to be merged.
@MainActor
final class SidewaysStuckProbeTests: XCTestCase {
    private static var automationWasEnabled: Int32?

    override class func setUp() {
        super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
        FrameHold.install()
    }

    override class func tearDown() {
        FrameHold.release()
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        super.tearDown()
    }

    /// Blocks the main thread, as heavy work on it does.
    private func block(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    private static let wide = CGSize(width: 874, height: 402)
    private static let tall = CGSize(width: 402, height: 874)

    // 1. The test's own mount (no host), frames running.
    func testAOpenBareFramesRunning() async throws {
        let m = try mount(hosted: false, size: Self.wide)
        defer { m.close() }
        await watch(m, "A bare open, frames running", seconds: 3)
    }

    // 2. The same mount with every animation frame held back, then let go.
    func testBOpenBareFramesHeld() async throws {
        for (size, text) in [(Self.wide, DynamicTypeSize.accessibility1), (CGSize(width: 667, height: 375), .accessibility3)] {
            FrameHold.hold()
            let m = try mount(hosted: false, size: size, textSize: text)
            await watch(m, "B bare open \(size) \(text), frames held", seconds: 6)
            FrameHold.release()
            await watch(m, "B bare open \(size) \(text), frames let go", seconds: 3)
            m.close()
        }
    }

    // 3. As the app opens it: inside PlaybackScreenHost, frames held.
    func testCOpenHostedFramesHeld() async throws {
        FrameHold.hold()
        let m = try mount(hosted: true, size: Self.wide)
        defer { m.close() }
        await watch(m, "C hosted open, frames held", seconds: 4)
        FrameHold.release()
        await watch(m, "C hosted open, frames let go", seconds: 2)
    }

    // 4. A turn as the app draws it, frames running.
    func testDTurnFramesRunning() async throws {
        let m = try mount(hosted: true, size: Self.tall)
        defer { m.close() }
        await watch(m, "D upright", seconds: 2)
        m.turn(to: Self.wide)
        await watch(m, "D turned, frames running", seconds: 3)
    }

    // 5. A turn with the main thread stalled: one long stall, then many short ones.
    func testETurnMainThreadStalled() async throws {
        for (name, stall, count) in [("one 4 s stall", 4.0, 1), ("30 stalls of 0.4 s", 0.4, 30), ("200 stalls of 0.05 s", 0.05, 200)] {
            let m = try mount(hosted: true, size: Self.tall)
            await watch(m, "E upright before \(name)", seconds: 2)
            m.turn(to: Self.wide)
            m.window.layoutIfNeeded()
            let ticks = FrameHold.ticks
            for index in 0..<count {
                block(stall)
                try await Task.sleep(for: .milliseconds(1))
                if index % 10 == 0 { log("E \(name), after stall \(index + 1)", m) }
            }
            log("E \(name), stalls over, \(FrameHold.ticks - ticks) frames seen", m)
            await watch(m, "E \(name), main thread free", seconds: 3)
            m.close()
        }
    }

    // 6. A turn with frames held, then let go: does it recover by itself?
    func testFTurnFramesHeld() async throws {
        let m = try mount(hosted: true, size: Self.tall)
        defer { m.close() }
        await watch(m, "F upright", seconds: 2)
        FrameHold.hold()
        m.turn(to: Self.wide)
        await watch(m, "F turned, frames held", seconds: 5)
        FrameHold.release()
        await watch(m, "F turned, frames let go", seconds: 3)
    }

    // 7. Turned, turned back and turned again before the first turn's animation ends, with stalls.
    func testGTurnBackAndForthStalled() async throws {
        let m = try mount(hosted: true, size: Self.tall)
        defer { m.close() }
        await watch(m, "G upright", seconds: 2)
        for size in [Self.wide, Self.tall, Self.wide, Self.tall, Self.wide] {
            m.turn(to: size)
            m.window.layoutIfNeeded()
            block(0.3)
            try await Task.sleep(for: .milliseconds(120))
        }
        await watch(m, "G turned back and forth", seconds: 4)
    }

    // MARK: - Watching

    private func line(_ m: Mounted) -> String {
        let nodes = MountedTree(window: m.window, previousKeyWindow: nil).nodes()
        func at(_ name: String, _ id: String) -> String {
            guard let f = nodes.first(where: { $0.identifier == id })?.frame else { return "\(name) none" }
            return "\(name) (\(r(f.minX)), \(r(f.minY)), \(r(f.width)), \(r(f.height)))"
        }
        return [at("play", "playback.play.button"), at("back", PlaybackLeadingControl.libraryExitIdentifier),
                at("share", "playback.shareMargins.button"), at("more", "playback.paneMenu.button"),
                at("record", "playback.interject.button"), at("card", "marginCard"), at("now", "playback.now.button"),
                at("margins", "playback.margins.button"), at("column", "playback.splitColumn")].joined(separator: "; ")
    }

    private func r(_ v: CGFloat) -> String { String(format: "%.1f", v) }

    private func log(_ what: String, _ m: Mounted) { print("#7139 \(what): \(line(m))") }

    /// Prints each change of the frames, with the time and the number of animation frames so far.
    private func watch(_ m: Mounted, _ what: String, seconds: Double) async {
        let start = ContinuousClock.now
        let firstTick = FrameHold.ticks
        var last = "", polls = 0, printed = 0
        while ContinuousClock.now - start < .seconds(seconds) {
            let now = line(m)
            polls += 1
            if now != last {
                last = now
                printed += 1
                if printed <= 40 { print("#7139 \(what) t=\(ContinuousClock.now - start) ticks=\(FrameHold.ticks - firstTick): \(now)") }
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        print("#7139 \(what) END polls=\(polls) changes=\(printed) ticks=\(FrameHold.ticks - firstTick) links=\(FrameHold.count) "
              + "reduceMotion=\(UIAccessibility.isReduceMotionEnabled): \(last)")
    }

    // MARK: - Mounting

    @MainActor
    private struct Mounted {
        let window: UIWindow
        let host: UIViewController
        let previousKeyWindow: UIWindow?

        func turn(to size: CGSize) {
            host.traitOverrides.verticalSizeClass = size.width > size.height ? .compact : .regular
            window.frame = CGRect(origin: .zero, size: size)
        }

        func close() {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }
    }

    private func mount(hosted: Bool, size: CGSize, textSize: DynamicTypeSize = .accessibility1) throws -> Mounted {
        let model = makeModel()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let screen = hosted ? AnyView(PlaybackScreenHost()) : AnyView(PlaybackScreen())
        let host = UIHostingController(rootView: AnyView(
            screen.environmentObject(model).environmentObject(Build23SharingCoordinator(model: model))
                .environment(\.dynamicTypeSize, textSize)))
        host.traitOverrides.verticalSizeClass = size.width > size.height ? .compact : .regular
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return Mounted(window: window, host: host, previousKeyWindow: previousKeyWindow)
    }

    private func makeModel() -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("stuck-probe-\(UUID().uuidString).sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        var item = ItemDetailState(id: "reach-podcast", title: "An episode", text: "")
        item.isNativeAudio = true
        item.mediaDurationMs = 3_600_000
        model.selectedItem = item.includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.transcriptBackedMedia.rawValue
        snapshot.status = .paused
        snapshot.currentMediaTimeMs = 1_200_000
        snapshot.currentPlaybackDurationMs = 3_600_000
        model.snapshot = snapshot
        let layer = ImportedCommentaryLayer(id: "reach-received", itemId: model.selectedItem.id, packageDigest: "digest-\(UUID().uuidString)",
            packageId: "package", itemIdentity: SharedItemIdentity(itemType: .podcast, title: "An episode"),
            displayLabel: "Reviewer", importedAt: Date(), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: false, revealMode: .companion)
        let record = ImportedCommentaryInterjection(id: "reach-note", layerId: layer.id, packageScopedId: "reach-note",
            createdAt: Date(), anchorEvidence: PortableAnchorEvidence(anchorType: .media),
            approvedTranscript: "A friend's words about this part", audioPath: nil, audioDurationMs: 2_000,
            resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 1_300_000, confidence: 1))
        model.selectedItem.importedCommentaryLayers = [layer]
        model.selectedItem.importedCommentaryInterjections = [layer.id: [record]]
        model.pendingImportedCommentary = ImportedCommentaryPrompt(layer: layer, interjection: record, index: 1, count: 1)
        return model
    }
}

/// Holds back every display link in the process, SwiftUI's included, as a simulator that draws no frames would; and
/// counts the frames of a link of its own.
@MainActor
private enum FrameHold {
    nonisolated(unsafe) static var held = false
    nonisolated(unsafe) static let links = NSHashTable<CADisplayLink>.weakObjects()
    nonisolated(unsafe) static var wantsRunning = Set<ObjectIdentifier>()
    static var ticks = 0
    static var count: Int { links.allObjects.count }
    private static var installed = false
    private static let ticker = Ticker()

    private final class Ticker: NSObject {
        @MainActor @objc func tick() { FrameHold.ticks += 1 }
    }

    static func install() {
        guard !installed else { return }
        installed = true
        swap(#selector(CADisplayLink.add(to:forMode:)), #selector(CADisplayLink.probe7139_add(to:forMode:)))
        swap(NSSelectorFromString("setPaused:"), #selector(CADisplayLink.probe7139_setPaused(_:)))
        CADisplayLink(target: ticker, selector: #selector(Ticker.tick)).add(to: .main, forMode: .common)
    }

    private static func swap(_ a: Selector, _ b: Selector) {
        guard let first = class_getInstanceMethod(CADisplayLink.self, a), let second = class_getInstanceMethod(CADisplayLink.self, b) else {
            XCTFail("no \(a) to hold frames with")
            return
        }
        method_exchangeImplementations(first, second)
    }

    static func hold() {
        guard !held else { return }
        for link in links.allObjects where !link.isPaused { wantsRunning.insert(ObjectIdentifier(link)) }
        held = true
        for link in links.allObjects { link.probe7139_setPaused(true) }
    }

    static func release() {
        guard held else { return }
        held = false
        for link in links.allObjects where wantsRunning.contains(ObjectIdentifier(link)) { link.isPaused = false }
        wantsRunning = []
    }
}

extension CADisplayLink {
    // After the swap these names reach the original methods.
    @objc nonisolated fileprivate func probe7139_add(to loop: RunLoop, forMode mode: RunLoop.Mode) {
        FrameHold.links.add(self)
        if FrameHold.held {
            FrameHold.wantsRunning.insert(ObjectIdentifier(self))
            probe7139_setPaused(true)
        }
        probe7139_add(to: loop, forMode: mode)
    }

    @objc nonisolated fileprivate func probe7139_setPaused(_ paused: Bool) {
        if FrameHold.held {
            if paused { FrameHold.wantsRunning.remove(ObjectIdentifier(self)) } else { FrameHold.wantsRunning.insert(ObjectIdentifier(self)) }
            probe7139_setPaused(true)
        } else {
            probe7139_setPaused(paused)
        }
    }
}
