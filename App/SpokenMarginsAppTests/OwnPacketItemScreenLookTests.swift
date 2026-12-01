@testable import SessionKit
@testable import SessionKitPersistence
import SessionKitSharing
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#5410): draws the item screen of the article "Marginalia" after the listener's own packet of
/// their written Margin came back through the real importer, first alone, then beside Ben's packet. Each picture is
/// printed into the test log as base64 lines `SMSHOT <name> <i>/<n> <data>`, with `SMNODE` lines for the labels.
@MainActor
final class OwnPacketItemScreenLookTests: XCTestCase {
    func testItemScreen() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let (model, root) = try makeModel()
        try sendBack(model: model, root: root)
        try await look("own-only", model: model)
        try importPacket(try packet(words: "Ben's own thought", packageId: "package-ben", label: "Ben", senderID: "ben-phone", root: root),
                         model: model, root: root, n: 2)
        try await look("own-and-ben", model: model)
    }

    private func look(_ name: String, model: Gate1AppModel) async throws {
        model.openItem(id: "look-item")
        print("SMNODE \(name) layers=\(model.selectedItem.importedCommentaryLayers.map { $0.displayLabel ?? "nil" }) records=\(model.selectedItem.importedCommentaryInterjections.values.flatMap { $0 }.map(\.approvedTranscript))")
        let coordinator = Build23SharingCoordinator(model: model)
        for (suffix, tall) in [("screen", false), ("tall", true)] {
            let mounted = try mount(LookHost(model: model, coordinator: coordinator), tall: tall)
            defer { mounted.close() }
            _ = try await mounted.waitForNode("the item title") { ($0.label ?? "").contains("Marginalia") }
            try await Task.sleep(for: .milliseconds(1500))
            mounted.window.layoutIfNeeded()
            let shotName = "\(name)-\(suffix)"
            for node in mounted.nodes() where !(node.label ?? "").isEmpty {
                print("SMNODE \(shotName) \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
            }
            shot(shotName, mounted.window)
        }
    }

    private func makeModel() throws -> (Gate1AppModel, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        try store.saveItem(Item(
            id: "look-item", title: "Marginalia", mediaType: "text", text: Self.text,
            externalReference: Self.article.canonicalURL, status: "ready"))
        try store.saveSession(Session(
            id: "look-session", itemId: "look-item", createdAt: Self.when, updatedAt: Self.when, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: "look-item", position: Position(), completionPercent: 0, playbackRate: 1))
        try store.saveInterjection(Interjection(
            id: "mine", itemId: "look-item", sessionId: "look-session", targetType: .item, targetId: "look-item", createdAt: Self.when,
            roughPercent: 2, anchor: Anchor(anchorType: .text, startChar: 20, endChar: 27, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "Desk margin one", cleanedTranscript: nil,
            displayText: "Desk margin one", status: "active", captureKind: .written))
        return (model, root)
    }

    private static let when = Date(timeIntervalSince1970: 1_790_000_000)
    private static let article = SharedItemIdentity(itemType: .text, canonicalURL: "https://en.wikipedia.org/wiki/Marginalia", title: "Marginalia")
    private static let text = "Marginalia are marks made in the margins of a book or other document. They may be scribbles, comments, or illuminations."

    /// The listener's own packet: written, its export recorded on the Margin as the app records it, then imported back.
    private func sendBack(model: Gate1AppModel, root: URL) throws {
        let store = try XCTUnwrap(model.store)
        let mine = try XCTUnwrap(try store.loadInterjections(sessionId: "look-session").first)
        let (url, manifest, selection) = try packet(words: mine.displayText ?? "", packageId: "package-mine", label: nil, senderID: "a-phone",
                                                   root: root, margin: mine)
        try SpokenMarginsPackageExportRecord.recordExport(manifest: manifest, selections: [selection], repository: store)
        try importPacket((url, manifest, selection), model: model, root: root, n: 1)
    }

    private func packet(
        words: String, packageId: String, label: String?, senderID: String, root: URL, margin: Interjection? = nil
    ) throws -> (URL, SpokenMarginsPackageManifest, ReviewedInterjectionSelection) {
        let selection = ReviewedInterjectionSelection(
            packageScopedId: "margin-0001",
            revision: InterjectionShareRevision(
                id: "revision-\(packageId)", interjectionId: margin?.id ?? "ben-1", itemId: margin?.itemId ?? "ben-item",
                sessionId: margin?.sessionId ?? "ben-session", createdAt: Self.when, approvedTranscript: words,
                anchorBefore: "", anchorAfter: "", status: .senderApproved),
            anchor: PortableAnchorEvidence(anchorType: .text, startChar: 20, endChar: 27),
            representation: .textOnly)
        let prepared = try SpokenMarginsPackageBuilder.prepare(
            packageId: packageId, createdAt: Self.when, item: Self.article, itemTransportSelection: .reference, selections: [selection],
            senderDisplayLabel: label, senderID: senderID)
        let url = root.appending(path: "\(packageId).spokenmargins")
        return (url, try SpokenMarginsPackageArchive.write(prepared, to: url), selection)
    }

    private func importPacket(_ sent: (URL, SpokenMarginsPackageManifest, ReviewedInterjectionSelection), model: Gate1AppModel, root: URL, n: Int) throws {
        let contents = try SpokenMarginsPackageArchive.read(from: sent.0, extractingAssetsTo: root.appending(path: "import-\(n)", directoryHint: .isDirectory))
        _ = try SpokenMarginsPackageImporter.importPackage(contents, itemId: "look-item", importedAt: Self.when, repository: try XCTUnwrap(model.store))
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
