@testable import SessionKit
@testable import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#5818): draws the item screen of "Marginalia" with Ana's and Ben's cards, then after Ana's
/// only Margin is hidden or reported. Each picture is printed into the test log as base64 lines
/// `SMSHOT <name> <i>/<n> <data>`, with `SMNODE` lines for the labels and ids on screen.
@MainActor
final class HiddenLayerItemLookTests: XCTestCase {
    private static let ana = "0123456789abcdef0123456789abcdef"

    func testTwoFriendsThenAnasLastMarginHidden() async throws {
        let (model, coordinator) = try makeModel(friends: [("ana", "Ana"), ("ben", "Ben")])
        defer { model.showMargin("layer-ana-margin") }
        try await look("two-before", model, coordinator)
        coordinator.send(.hideMargin(layerID: "layer-ana", marginID: "layer-ana-margin"))
        try await settle(model, coordinator)
        try await look("two-after", model, coordinator)
    }

    func testTwoFriendsAfterAtAX5AndDark() async throws {
        let (model, coordinator) = try makeModel(friends: [("ana", "Ana"), ("ben", "Ben")])
        defer { model.showMargin("layer-ana-margin") }
        coordinator.send(.hideMargin(layerID: "layer-ana", marginID: "layer-ana-margin"))
        try await settle(model, coordinator)
        try await look("two-after-dark", model, coordinator, dark: true)
        try await look("two-after-ax5", model, coordinator, ax5: true)
    }

    func testOnlyFriendReported() async throws {
        let (model, coordinator) = try makeModel(friends: [("ana", "Ana")])
        defer { model.showMargin("layer-ana-margin") }
        await model.hideMargins(ofReportedLayer: "layer-ana")
        try await settle(model, coordinator)
        try await look("only-after", model, coordinator)
    }

    private func settle(_ model: Gate1AppModel, _ coordinator: Build23SharingCoordinator) async throws {
        try await pollUntil(timeout: .seconds(10)) {
            model.selectedItem.importedCommentaryInterjections["layer-ana", default: []].isEmpty
        }
        await model.settleItemReload()
        print("SMNODE cards=\(coordinator.importedLayers.map { "\($0.senderLabel):\($0.margins.count)" })")
        fflush(stdout)
    }

    private func look(
        _ name: String, _ model: Gate1AppModel, _ coordinator: Build23SharingCoordinator, dark: Bool = false, ax5: Bool = false
    ) async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let mounted = try mount(LookHost(model: model, coordinator: coordinator), dark: dark, ax5: ax5)
        defer { mounted.close() }
        _ = try await mounted.waitForNode("the item title") { ($0.label ?? "").contains("Marginalia") }
        try await Task.sleep(for: .milliseconds(1500))
        mounted.window.layoutIfNeeded()
        for node in mounted.nodes() where !(node.label ?? "").isEmpty {
            print("SMNODE \(name) \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
        }
        shot(name, mounted.window)
        fflush(stdout)
    }

    private static let when = Date(timeIntervalSince1970: 1_790_000_000)
    private static let text = "Marginalia are marks made in the margins of a book or other document. They may be scribbles, comments, or illuminations."

    private func makeModel(friends: [(String, String)]) throws -> (Gate1AppModel, Build23SharingCoordinator) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let identity = SharedItemIdentity(itemType: .text, canonicalURL: "https://en.wikipedia.org/wiki/Marginalia", title: "Marginalia")
        try store.saveItem(Item(
            id: "look-item", title: "Marginalia", mediaType: "text", text: Self.text,
            externalReference: identity.canonicalURL, status: "ready"))
        for (index, (key, label)) in friends.enumerated() {
            let id = "layer-\(key)"
            try store.saveImportedCommentaryLayer(ImportedCommentaryLayer(
                id: id, itemId: "look-item", packageDigest: "digest-\(id)", packageId: "package-\(id)", itemIdentity: identity,
                displayLabel: label, importedAt: Self.when.addingTimeInterval(Double(index) * 10),
                senderId: key == "ana" ? Self.ana : nil))
            try store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
                id: "\(id)-margin", layerId: id, packageScopedId: "margin-0001", createdAt: Self.when,
                anchorEvidence: PortableAnchorEvidence(anchorType: .text, startChar: 20, endChar: 27),
                approvedTranscript: "\(label)'s note on the margins"))
        }
        model.openItem(id: "look-item")
        let coordinator = Build23SharingCoordinator(model: model)
        print("SMNODE start cards=\(coordinator.importedLayers.map { "\($0.senderLabel):\($0.margins.count)" })")
        return (model, coordinator)
    }

    private func mount(_ view: LookHost, dark: Bool, ax5: Bool) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        var frame = scene.screen.bounds
        frame.size.height = ax5 ? 4000 : 2400
        window.frame = frame
        if dark { window.overrideUserInterfaceStyle = .dark }
        if ax5 { window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge }
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    private func shot(_ name: String, _ window: UIWindow) {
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
