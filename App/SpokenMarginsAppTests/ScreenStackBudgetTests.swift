@testable import SessionKit
import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Every screen the owner opens stays well inside an iPhone's 1 MB main-thread stack (#5993).
///
/// Build 39 crashed on the owner's iPhone when the player opened (fixed by #5994), then again when an item's page opened from
/// a Library row: SwiftUI builds a newly shown screen's views in one call stack, through the screen's whole static type, and
/// the item page took 1,328 KB. The simulator limit (#5995) only says over 1,008 KB or not, and no test opened the item page
/// from the app's root, so the second screen shipped. This mounts the app's real root, `Gate1RootView`, opens each screen and
/// transition the way the app does, measures the deepest main-thread stack each one touched (``StackHighWater``), and holds
/// every one to ``budgetBytes``, well under the limit, so the next screen that grows fails here and not on a phone.
/// With the item page as it was in Build 39, this test crashes at the Library row step under the limit, as the phone did.
///
/// It covers only the screens it opens. A new screen, or one reached another way, needs a step here. Measuring every
/// view type's metadata cost in the binary was tried and did not catch the old item page (63 KB, against 1,328 KB to
/// open it), so a source scan or a type measurement is no stand-in for opening the screen.
///
/// Debug simulator builds use more stack than the phone's Release build (1,424 KB against 1,200 KB for the player before
/// #5994), and this test starts from XCTest's own frames, so the numbers here run high, which is the safe direction.
@MainActor
final class ScreenStackBudgetTests: XCTestCase {
    /// About 60% of the 1,008 KB the simulator allows: room for a phone's other frames and for screens to grow.
    static let budgetBytes = 600 * 1024

    private var restoreTerms: (() -> Void)?
    private var automationWas: Int32?

    override func setUp() {
        super.setUp()
        restoreTerms = acceptTerms()
        automationWas = AccessibilityAutomation.enable()
    }

    override func tearDown() {
        if let automationWas { AccessibilityAutomation.set(automationWas) }
        restoreTerms?()
        super.tearDown()
    }

    func testEveryScreenAndTransitionStaysWellInsideAnIPhonesStack() throws {
        _ = try XCTUnwrap(IPhoneStackLimit.installedMainThreadGuard, "the iPhone stack limit is not installed in the test host (#5995)")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let first = "item-pill"
        // The seed holds one item outside UI tests; a filler row is the second, for opening one item while another plays.
        let store = try XCTUnwrap(model.store)
        for filler in UITestingLaunchSeed.libraryFillerItems(count: 1, fixtureAddedAt: Date()) { try store.seed(item: filler) }
        try model.refreshLibraryRows(store: store)
        let second = try XCTUnwrap(model.libraryItems.first { $0.id != first }?.id, "the seeded Library has a second item")
        let root = try RootMount(model: model)
        defer { root.close() }

        var readings: [(step: String, bytes: Int, partial: Bool)] = []
        func step(_ name: String, _ action: () -> Void, until done: () -> Bool) {
            let reading = StackHighWater.measure(window: 1_200 * 1024) {
                action()
                root.settle(until: done)
            }
            readings.append((name, reading.deepestBytes, reading.reachedWindowBottom))
            XCTAssertTrue(done(), "\(name): the screen never got there")
        }

        step("Library at launch", {}, until: { model.screen == .home })
        step("Item page from a Library row (the 18:49 crash)", { model.openItemFromTap(id: first) },
             until: { model.screen == .item && model.selectedItem.id == first })
        step("Player started from the item page", { _ = model.startItem(id: first); model.openPlayback() },
             until: { model.screen == .playback })
        step("Player: Timeline pane", { _ = root.tree.press { $0.identifier == "playback.timeline.button" } }, until: { true })
        step("Player: Margins pane", { _ = root.tree.press { $0.identifier == "playback.margins.button" } }, until: { true })
        step("Player: back to Now", { _ = root.tree.press { $0.identifier == "playback.now.button" } }, until: { true })
        step("Home with the mini player", { model.openHome() }, until: { model.screen == .home })
        step("Another item's page while one plays", { model.openItemFromTap(id: second) },
             until: { model.screen == .item && model.selectedItem.id == second })
        step("Player from the mini player", { model.openPlayback() }, until: { model.screen == .playback })
        step("Player in landscape", { root.resize(to: CGSize(width: 852, height: 393)) }, until: { true })
        step("Player back in portrait", { root.resize(to: CGSize(width: 393, height: 852)) }, until: { true })
        step("Share Margins sheet", { model.isSharingInterjectionsPresented = true },
             until: { root.tree.window.rootViewController?.presentedViewController != nil })
        step("Share sheet closed", { model.isSharingInterjectionsPresented = false },
             until: { root.tree.window.rootViewController?.presentedViewController == nil })
        step("Export", { model.openExport(sessionId: model.snapshot.sessionId) }, until: { model.screen == .export })
        step("Item page again, from Export", { model.openItem(id: first) }, until: { model.screen == .item })

        let report = readings.map { "\($0.step): \($0.bytes / 1024) KB\($0.partial ? "+" : "")" }.joined(separator: "\n")
        print("Screen stack budget (#5993), budget \(Self.budgetBytes / 1024) KB:\n\(report)")
        let attachment = XCTAttachment(string: report)
        attachment.name = "screen-stack-readings"
        attachment.lifetime = .keepAlways
        add(attachment)
        for reading in readings {
            XCTAssertLessThanOrEqual(reading.bytes, Self.budgetBytes,
                "\(reading.step) touched \(reading.bytes / 1024) KB of main-thread stack, over the \(Self.budgetBytes / 1024) KB budget "
                + "(an iPhone has 1,024 KB). Put the screen's deep parts behind AnyView or in their own view. All readings:\n\(report)")
        }
    }

    /// The Terms gate holds text playback on a fresh simulator, so accept them for the test and put them back.
    private func acceptTerms() -> () -> Void {
        let keys = [SpokenMarginsTerms.acceptanceVersionKey, SpokenMarginsTerms.acceptanceDateKey]
        let prior = keys.map { UserDefaults.standard.object(forKey: $0) }
        SpokenMarginsTerms.recordAcceptance()
        return {
            for (key, value) in zip(keys, prior) {
                if let value { UserDefaults.standard.set(value, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
    }
}

/// The app's real root view with the objects the app gives it (SpokenMarginsApp.swift), in its own key window. Also
/// used by `PlaybackOpensOnItsSideTests` (#6098).
@MainActor
final class RootMount {
    let tree: MountedTree
    private let host: UIViewController
    private let keep: [AnyObject]

    /// `splitProbe` hears, on each evaluation of the player's body, whether it draws the landscape split (#6098).
    init(model: Gate1AppModel, splitProbe: PlaybackSplitProbe? = nil) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let coordinator = Build23SharingCoordinator(model: model)
        let guide = FirstRunGuideModel()
        let drawer = Self.drawer(model: model, guide: guide)
        let bridge = BridgeService(store: nil)
        let host = UIHostingController(rootView: AnyView(
            Gate1RootView()
                .environmentObject(model)
                .environmentObject(coordinator)
                .environmentObject(drawer)
                .environmentObject(guide)
                .environment(\.firstRunGuide, guide)
                .environmentObject(bridge)
                .environment(\.playbackSplitProbe, splitProbe)))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.host = host
        self.keep = [coordinator, guide, drawer, bridge]
        self.tree = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    /// Turns the run loop, laying out each turn, until `done` holds and a few turns more, so views SwiftUI builds a
    /// turn late (behind `AnyView`, in sheets) are built inside the measurement too.
    func settle(until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(10)
        var extraTurns = 15
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            tree.window.layoutIfNeeded()
            if done() {
                extraTurns -= 1
                if extraTurns == 0 { return }
            }
        }
    }

    func resize(to size: CGSize) {
        host.traitOverrides.verticalSizeClass = size.width > size.height ? .compact : .regular
        tree.window.frame = CGRect(origin: .zero, size: size)
    }

    func close() {
        _ = keep
        tree.close()
    }

    private static func drawer(model: Gate1AppModel, guide: FirstRunGuideModel) -> CatalogDrawerModel {
        return CatalogDrawerModel(
            store: nil, // no catalog: nothing here opens the drawer
            subscriptions: { [] },
            follow: { _ in throw CancellationError() },
            packetOpenFailures: PacketOpenFailurePresenter(),
            packs: CatalogDrawerPackActions(
                followQuietly: { _ in "quiet" },
                refreshAfterBatch: {},
                notForMe: { .empty },
                currentNotForMe: { .empty },
                hiddenSources: { [] },
                hide: { _, _ in },
                showAgain: { _ in },
                unfollow: { _, _ in false }
            ),
            guide: guide
        )
    }
}
