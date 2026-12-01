@testable import SessionKit
@testable import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#5416): draws the item screen of "Marginalia" the way a relaunch opens it, with Ben's answer
/// from a file and Ana's newer answer through a share link's reply box, both replying to the listener's own Margin. Each
/// picture is printed into the test log as base64 lines `SMSHOT <name> <i>/<n> <data>`, with `SMNODE` lines for labels.
@MainActor
final class ReplyBoxReceiptLookTests: XCTestCase {
    func testItemScreenAfterRelaunch() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let model = try makeModel()
        model.openItem(id: "look-item")
        let coordinator = Build23SharingCoordinator(model: model)
        print("SMNODE start records=\(model.replyBoxes.records.count) intro=\(coordinator.introReceipt?.title ?? "nil")")
        try await pollUntil(timeout: .seconds(5)) { !model.replyBoxes.records.isEmpty }
        print("SMNODE loaded records=\(model.replyBoxes.records.count) intro=\(coordinator.introReceipt?.title ?? "nil") "
              + "cards=\(coordinator.importedLayers.map { "\($0.senderLabel ?? "nil"):\($0.receipt == nil ? "none" : "offer")" })")
        for (suffix, tall) in [("screen", false), ("tall", true)] {
            let mounted = try mount(LookHost(model: model, coordinator: coordinator), tall: tall)
            defer { mounted.close() }
            _ = try await mounted.waitForNode("the item title") { ($0.label ?? "").contains("Marginalia") }
            try await Task.sleep(for: .milliseconds(1500))
            mounted.window.layoutIfNeeded()
            let shotName = "receipts-\(suffix)"
            for node in mounted.nodes() where !(node.label ?? "").isEmpty {
                print("SMNODE \(shotName) \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
            }
            shot(shotName, mounted.window)
        }
    }

    private static let when = Date(timeIntervalSince1970: 1_790_000_000)
    private static let text = "Marginalia are marks made in the margins of a book or other document. They may be scribbles, comments, or illuminations."

    private func makeModel() throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let identity = SharedItemIdentity(itemType: .text, canonicalURL: "https://en.wikipedia.org/wiki/Marginalia", title: "Marginalia")
        let mine = MarginPacketIdentity(packageDigest: String(repeating: "a", count: 64), packageScopedId: "margin-0001")
        try store.saveItem(Item(
            id: "look-item", title: "Marginalia", mediaType: "text", text: Self.text,
            externalReference: identity.canonicalURL, status: "ready"))
        try store.saveSession(Session(
            id: "look-session", itemId: "look-item", createdAt: Self.when, updatedAt: Self.when, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: "look-item", position: Position(), completionPercent: 0, playbackRate: 1))
        try store.saveInterjection(Interjection(
            id: "mine", itemId: "look-item", sessionId: "look-session", targetType: .item, targetId: "look-item", createdAt: Self.when,
            roughPercent: 2, anchor: Anchor(anchorType: .text, startChar: 20, endChar: 27, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "Desk margin one", cleanedTranscript: nil,
            displayText: "Desk margin one", status: "active", captureKind: .written).recordingShare(as: mine))
        for (id, label, offset) in [("layer-ben-file", "Ben", 10.0), ("layer-ana-box", "Ana", 20.0)] {
            try store.saveImportedCommentaryLayer(ImportedCommentaryLayer(
                id: id, itemId: "look-item", packageDigest: "digest-\(id)", packageId: "package-\(id)", itemIdentity: identity,
                displayLabel: label, importedAt: Self.when.addingTimeInterval(offset)))
            try store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
                id: "\(id)-margin", layerId: id, packageScopedId: "margin-0001", createdAt: Self.when,
                anchorEvidence: PortableAnchorEvidence(anchorType: .text, startChar: 20, endChar: 27),
                approvedTranscript: "\(label)'s answer", replyLinks: [MarginReplyLink.replying(to: mine, parentConversationId: nil)]))
        }
        try store.saveReplyBox(ReplyBoxRecord(
            box: .random(), linkId: String(repeating: "b", count: 32), itemId: "look-item", sharedPackageDigest: "sha256:shared",
            createdAt: Self.when, expiresAt: Date().addingTimeInterval(30 * 86_400), cursor: 1,
            answers: [.init(seq: 1, layerId: "layer-ana-box")]))
        return model
    }

    private func mount(_ view: LookHost, tall: Bool) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        var frame = scene.screen.bounds
        if tall { frame.size.height = 2400 }
        window.frame = frame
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
