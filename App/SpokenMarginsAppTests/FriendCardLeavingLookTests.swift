@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway look for #6141 (do not merge): the real item screen with two friends' cards, scrolled into Ana's, before and
/// after her card goes, at the default size (light and dark) and AX5. Prints SMSHOT chunks and SMNODE lines.
@MainActor
final class FriendCardLeavingLookTests: XCTestCase {
    private var automationWas: Int32?
    private var hiddenSenders: [String] = []
    private var model: Gate1AppModel?

    override func setUp() {
        super.setUp()
        automationWas = AccessibilityAutomation.enable()
    }

    override func tearDown() {
        for sender in hiddenSenders { model?.showSender(sender) }
        hiddenSenders = []
        if let automationWas { AccessibilityAutomation.set(automationWas) }
        super.tearDown()
    }

    func testDefaultLight() async throws { try await look("default-light", size: .large, dark: false, into: -60, ids: ["ana", "ben"]) }
    func testDefaultDark() async throws { try await look("default-dark", size: .large, dark: true, into: -60, ids: ["ana", "ben"]) }
    func testAX5Light() async throws { try await look("ax5-light", size: .accessibilityExtraExtraExtraLarge, dark: false, into: 400, ids: ["ana", "ben"]) }
    func testAX5Dark() async throws { try await look("ax5-dark", size: .accessibilityExtraExtraExtraLarge, dark: true, into: 400, ids: ["ana", "ben"]) }
    func testAX5OnlyCard() async throws { try await look("ax5-only", size: .accessibilityExtraExtraExtraLarge, dark: false, into: 400, ids: ["ana"]) }
    func testAX5LastCard() async throws {
        try await look("ax5-last", size: .accessibilityExtraExtraExtraLarge, dark: false, into: 400, ids: ["ana", "ben"], hides: "ben")
    }

    private func look(_ name: String, size: UIContentSizeCategory, dark: Bool, into: CGFloat, ids: [String],
                      hides: String = "ana") async throws {
        let (model, coordinator) = try openItemWithFriends(ids)
        let mounted = try mount(model: model, coordinator: coordinator, size: size, dark: dark)
        defer { mounted.close() }
        let scroll = try await pageScrollView(mounted)
        let card = try await mounted.waitForNode("the card") { $0.identifier == "build23.imported.layer.\(hides).provenance" }
        try await scrollContent(scroll, in: mounted, toTop: windowFrame(card, in: mounted).minY + into)
        report(name, "before", scroll, mounted)
        shoot(mounted, "\(name)-before")
        coordinator.send(.hideSender(layerID: hides))
        await model.settleItemReload()
        try await pollUntil(timeout: .seconds(20)) { !coordinator.importedLayers.contains { $0.id == hides } }
        try await settle(scroll)
        report(name, "after", scroll, mounted)
        shoot(mounted, "\(name)-after")
    }

    private func report(_ name: String, _ stage: String, _ scroll: UIScrollView, _ mounted: MountedTree) {
        let shown = scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: mounted.window)
        print("SMNODE \(name) \(stage) offset=\(scroll.contentOffset.y) inset=\(scroll.adjustedContentInset.top) shown=\(shown.minY)...\(shown.maxY) content=\(scroll.contentSize.height)")
        for node in mounted.nodes() {
            let frame = windowFrame(node, in: mounted)
            guard frame.maxY > shown.minY - 200, frame.minY < shown.maxY + 200 else { continue }
            print("SMNODE \(name) \(stage) y=\(Int(frame.minY))...\(Int(frame.maxY)) id=\(node.identifier ?? "-") label=\(String((node.label ?? "-").prefix(60)))")
        }
        fflush(stdout)
    }

    private func shoot(_ mounted: MountedTree, _ name: String) {
        let window = mounted.window
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.jpegData(compressionQuality: 0.6) else { return }
        let text = data.base64EncodedString()
        let chunks = stride(from: 0, to: text.count, by: 8000).map { start -> String in
            let from = text.index(text.startIndex, offsetBy: start)
            let to = text.index(from, offsetBy: min(8000, text.count - start))
            return String(text[from..<to])
        }
        for (index, chunk) in chunks.enumerated() { print("SMSHOT \(name) \(index + 1)/\(chunks.count) \(chunk)") }
        fflush(stdout)
    }

    private func openItemWithFriends(_ ids: [String]) throws -> (Gate1AppModel, Build23SharingCoordinator) {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        self.model = model
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        for id in ids {
            let sender = UUID().uuidString.replacingOccurrences(of: "-", with: "")
            let layer = ImportedCommentaryLayer(
                id: id, itemId: "item-pill", packageDigest: "digest-\(UUID().uuidString)", packageId: "package-\(id)",
                itemIdentity: SharedItemIdentity(itemType: .text, title: "Source"),
                displayLabel: id.capitalized, importedAt: Date(), sourceResolutionStatus: .resolved,
                isEnabled: true, isMuted: false, revealMode: .companion, senderId: sender)
            let margin = ImportedCommentaryInterjection(
                id: "\(id)-note", layerId: id, packageScopedId: "\(id)-note", createdAt: Date(),
                anchorEvidence: PortableAnchorEvidence(anchorType: .media),
                approvedTranscript: "\(id.capitalized)'s thought about this part, long enough to wrap onto a few lines.",
                audioPath: nil, audioDurationMs: 2_000,
                resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 1_000, confidence: 1))
            _ = try store.importCommentaryLayer(layer, interjections: [margin])
            hiddenSenders.append(sender)
        }
        model.openItem(id: "item-pill")
        return (model, Build23SharingCoordinator(model: model))
    }

    private func mount(model: Gate1AppModel, coordinator: Build23SharingCoordinator, size: UIContentSizeCategory,
                       dark: Bool) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.traitOverrides.preferredContentSizeCategory = size
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        let view = NavigationStack { ExperienceItemDetailScreen() }
            .environmentObject(model)
            .environmentObject(coordinator)
            .environment(\.dynamicTypeSize, DynamicTypeSize(size) ?? .large)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    private func pageScrollView(_ mounted: MountedTree) async throws -> UIScrollView {
        var found: UIScrollView?
        try await pollUntil(timeout: .seconds(20)) {
            mounted.window.layoutIfNeeded()
            var all: [UIScrollView] = []
            func walk(_ view: UIView) {
                if let scroll = view as? UIScrollView, scroll.isScrollEnabled, scroll.bounds.height > 200 { all.append(scroll) }
                view.subviews.forEach(walk)
            }
            walk(mounted.window)
            found = all.max { $0.bounds.height < $1.bounds.height }
            return found != nil
        }
        return try XCTUnwrap(found)
    }

    private func scrollContent(_ scroll: UIScrollView, in mounted: MountedTree, toTop windowY: CGFloat) async throws {
        let shown = scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: mounted.window)
        let maxOffset = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        let target = min(scroll.contentOffset.y + windowY - shown.minY, maxOffset)
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: target), animated: false)
        try await settle(scroll)
    }

    private func settle(_ scroll: UIScrollView) async throws {
        var last = ""
        var sameReads = 0
        try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
            scroll.window?.layoutIfNeeded()
            let reading = "\(scroll.contentOffset.y) \(scroll.contentSize.height)"
            sameReads = reading == last ? sameReads + 1 : 0
            last = reading
            return sameReads >= 2
        }
        try await Task.sleep(for: .milliseconds(600)) // the card's fade, for the picture only
    }

    private func windowFrame(_ node: AccessibilityNode, in mounted: MountedTree) -> CGRect {
        mounted.window.convert(node.frame, from: mounted.window.screen.coordinateSpace)
    }
}
