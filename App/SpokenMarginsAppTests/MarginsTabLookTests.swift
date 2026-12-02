@testable import SessionKit
@testable import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#5658): draws the arrival preview (reached by pressing Play on the item screen of a fresh
/// item with friends' unheard Margins) and the playback screen's Margins tab, on the Margins tab UI-test fixture
/// (`MarginsTabUITestSeed`: your three Margins, Sam's and Rae's). Each picture is printed into the test log as base64
/// lines `SMSHOT <name> <i>/<n> <data>`, with `SMNODE` lines for labels.
@MainActor
final class MarginsTabLookTests: XCTestCase {
    func testArrivalPreviewAndMarginsTab() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let model = try makeModel()
        model.openItem(id: UITestingLaunchSeed.podcastItemId)
        model.refreshMarginRows()
        let source = MarginsTabSource(model: model)
        print("SMNODE rows \(source.rows.map { "\($0.id)|\($0.shownName)|\($0.hearing)|\($0.timeMs ?? -1)" })")
        print("SMNODE ownFound \(source.rows.filter { $0.hearing == .yours }.map { source.ownRow($0) != nil })")
        print("SMNODE gate place=nil shows=\(MarginsArrivalPreview.shows(source.rows, resumePlace: model.selectedItemPreferredContinuationSession?.position, hasFinishedSession: false))")
        print("SMNODE next780 \(String(describing: source.nextSkip(playheadMs: 780_000, autoplay: model.marginsAutoplay)))")

        // 1. Item screen → Play → the arrival preview.
        let coordinator = Build23SharingCoordinator(model: model)
        for size in [ContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let mounted = try mount(LookHost(model: model, coordinator: coordinator), size: size)
            defer { mounted.close() }
            _ = try await mounted.waitForNode("Play") { $0.identifier == "item.start.button" }
            try await Task.sleep(for: .milliseconds(800))
            XCTAssertTrue(mounted.press { $0.identifier == "item.start.button" }, "Play pressed")
            _ = try await mounted.waitForNode("the arrival preview") { $0.identifier == "arrival.startUnheard" }
            try await Task.sleep(for: .milliseconds(1500))
            let name = "arrival-\(size == .large ? "default" : "ax3")"
            dump(name, mounted)
            shotPresented(name, mounted.window)
            mounted.window.rootViewController?.presentedViewController?.dismiss(animated: false)
        }

        // 2. The Margins tab on its own, as the playback screen draws it.
        for size in [ContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let mounted = try mount(
                PlaybackMarginsView().environmentObject(model).background(AppColors.listeningBackground.ignoresSafeArea()),
                size: size, tall: true)
            defer { mounted.close() }
            _ = try await mounted.waitForNode("the count") { $0.identifier == "playback.margins.count" }
            try await Task.sleep(for: .milliseconds(1500))
            let name = "tab-\(size == .large ? "default" : "ax3")"
            dump(name, mounted)
            shot(name, mounted.window)
        }
    }

    private func dump(_ name: String, _ mounted: MountedTree) {
        for node in mounted.nodes() where !(node.label ?? "").isEmpty || node.identifier != nil {
            print("SMNODE \(name) \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
        }
    }

    private func makeModel() throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let seed = UITestingLaunchSeed.offlinePodcast(title: "Tides", durationSeconds: 1_500)
        let item = try XCTUnwrap(seed.item)
        try store.seed(item: item)
        let now = Date()
        var session = UITestingLaunchSeed.podcastSession(placeSeconds: 0, durationSeconds: 1_500, now: now)
        session.id = MarginsTabUITestSeed.sessionId
        try store.saveSession(session)
        let audioPath: (String) -> String = { root.appending(path: "\($0).caf").path }
        for margin in MarginsTabUITestSeed.ownMargins(createdAt: now, audioPath: audioPath) { try store.saveInterjection(margin) }
        for layer in MarginsTabUITestSeed.layers(importedAt: now) {
            _ = try store.importCommentaryLayer(
                layer, interjections: MarginsTabUITestSeed.friendMargins(layerId: layer.id, createdAt: now, audioPath: audioPath))
        }
        try model.refreshLibraryRows(store: store)
        return model
    }

    private func mount(_ view: some View, size: ContentSizeCategory, tall: Bool = false) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        var frame = scene.screen.bounds
        if tall { frame.size.height = 2400 }
        window.frame = frame
        window.traitOverrides.preferredContentSizeCategory = UIContentSizeCategory(size)
        window.rootViewController = UIHostingController(rootView: view.environment(\.sizeCategory, size))
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    /// The presented cover's own view, drawn into the window's bounds.
    private func shotPresented(_ name: String, _ window: UIWindow) {
        var top = window.rootViewController
        while let next = top?.presentedViewController { top = next }
        print("SMNODE \(name) presented=\(String(describing: type(of: top as Any)))")
        shot(name, window)
    }

    private func shot(_ name: String, _ window: UIWindow) {
        window.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData()?.base64EncodedString() else { return XCTFail("\(name): no PNG") }
        let chunk = 8000
        let count = (data.count + chunk - 1) / chunk
        var start = data.startIndex
        for index in 1...count {
            let end = data.index(start, offsetBy: chunk, limitedBy: data.endIndex) ?? data.endIndex
            print("SMSHOT \(name) \(index)/\(count) \(data[start..<end])")
            start = end
        }
    }
}

private struct LookHost: View {
    @ObservedObject var model: Gate1AppModel
    let coordinator: Build23SharingCoordinator

    var body: some View {
        NavigationStack { ExperienceItemDetailScreen() }
            .environmentObject(model)
            .environmentObject(coordinator)
    }
}
