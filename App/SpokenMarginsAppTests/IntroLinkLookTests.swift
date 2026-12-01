@testable import SessionKit
@testable import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#4784): draws a friend's item that arrived by an introduction link, and the Share sheet the
/// listener's reply opens, into the test log as PNGs (`SMSHOT <name> <i>/<n> <data>`), with `SMNODE` lines for labels.
/// The before twin (off main) records the link as main does, with no introduction mark.
@MainActor
final class IntroLinkLookTests: XCTestCase {
    private static let linkID = "4784abcdef0123456789abcdef012345"
    private static let when = Date().addingTimeInterval(-3_600)
    private static let text = "Marginalia are marks made in the margins of a book or other document. They may be scribbles, comments, or illuminations."
    private var savedDefaults: [String: Any?] = [:]

    override func setUp() async throws {
        for key in [FriendLinkSignals.defaultsKey, "shareLinkIntroLinks.v1"] {
            savedDefaults[key] = UserDefaults.standard.object(forKey: key)
        }
    }

    override func tearDown() async throws {
        for (key, value) in savedDefaults {
            if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
    }

    /// What `ShareLinkOpener` records for this link. AFTER: the preview said `"answers": "none"`.
    private func recordArrival() {
        let token = String(repeating: "ab", count: 32)
        ShareLinkIntroMarks().record(id: Self.linkID)
        FriendLinkSignals().recordArrival(id: Self.linkID, token: token, offered: true, intro: true, now: Date())
    }

    func testItemScreen() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        recordArrival()
        let model = try makeModel(withReply: false)
        model.openItem(id: "look-item")
        let coordinator = Build23SharingCoordinator(model: model)
        let signal = FriendLinkSignals().signal(for: Self.linkID, now: Date())
        print("SMNODE item signal offered=\(signal?.offered.description ?? "nil") layers=\(model.selectedItem.importedCommentaryLayers.map { "\($0.displayLabel ?? "nil"):\($0.shareLinkId ?? "nil")" })")
        let mounted = try mount(AnyView(ItemHost(model: model, coordinator: coordinator)))
        defer { mounted.close() }
        _ = try await mounted.waitForNode("the item title") { ($0.label ?? "").contains("Marginalia") }
        try await Task.sleep(for: .milliseconds(2500))
        mounted.window.layoutIfNeeded()
        for node in mounted.nodes() where !(node.label ?? "").isEmpty {
            print("SMNODE item \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
        }
        shot("item", mounted.window)
    }

    func testReplyShareSheet() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        recordArrival()
        let model = try makeModel(withReply: true)
        model.openItem(id: "look-item")
        model.refreshMarginRows()
        try await pollUntil(timeout: .seconds(10)) { model.replyBackOffer(itemID: "look-item") != nil }
        let offer = try XCTUnwrap(model.replyBackOffer(itemID: "look-item"), "no reply offer")
        print("SMNODE offer title=\"\(offer.title)\" caption=\"\(offer.caption ?? "nil")\"")
        print("SMNODE cards saved=\"\(model.friendAnswerSavedCard?.detail ?? "nil")\"")
        model.openReplyBackExport(itemID: "look-item")
        let coordinator = Build23SharingCoordinator(model: model)
        let view = SheetHost {
            Build23SenderSharingExperience(coordinator: coordinator)
                .environmentObject(model)
        }
        let mounted = try mount(AnyView(view))
        defer { mounted.close() }
        _ = try await mounted.waitForNode("sheet heading") { $0.identifier == "build23.sender.heading" }
        try await settle(mounted.window)
        for node in mounted.nodes() where !(node.label ?? "").isEmpty {
            print("SMNODE sheet \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
        }
        shot("sheet", mounted.window)
    }

    private func makeModel(withReply: Bool) throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let identity = SharedItemIdentity(itemType: .text, canonicalURL: "https://en.wikipedia.org/wiki/Marginalia", title: "Marginalia")
        try store.saveItem(Item(
            id: "look-item", title: "Marginalia", mediaType: "text", text: Self.text,
            externalReference: identity.canonicalURL, status: "ready"))
        try store.saveSession(Session(
            id: "look-session", itemId: "look-item", createdAt: Self.when, updatedAt: Self.when, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .itemTextTTS, currentTargetId: "look-item", position: Position(), completionPercent: 0, playbackRate: 1))
        let cole = MarginPacketIdentity(packageDigest: "digest-layer-cole", packageScopedId: "margin-0001")
        try store.saveImportedCommentaryLayer(ImportedCommentaryLayer(
            id: "layer-cole", itemId: "look-item", packageDigest: cole.packageDigest, packageId: "package-cole", itemIdentity: identity,
            displayLabel: "Cole", importedAt: Self.when, shareLinkId: Self.linkID))
        try store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
            id: "layer-cole-margin", layerId: "layer-cole", packageScopedId: cole.packageScopedId, createdAt: Self.when,
            anchorEvidence: PortableAnchorEvidence(anchorType: .text, startChar: 20, endChar: 27),
            approvedTranscript: "Welcome. This is what a Margin sounds like."))
        if withReply {
            try store.saveInterjection(Interjection(
                id: "mine", itemId: "look-item", sessionId: "look-session", targetType: .item, targetId: "look-item",
                createdAt: Date().addingTimeInterval(-10), roughPercent: 2,
                anchor: Anchor(anchorType: .text, startChar: 20, endChar: 27, anchorBefore: "", anchorAfter: ""),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "My answer", cleanedTranscript: nil,
                displayText: "My answer", status: "active", captureKind: .written,
                replyTo: MarginReplyLink.replying(to: cole, parentConversationId: nil)))
        }
        return model
    }

    private func mount(_ view: AnyView) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    private func settle(_ window: UIWindow) async throws {
        try await pollUntil(timeout: .seconds(10)) {
            chain(window).allSatisfy { !$0.isBeingPresented && !$0.isBeingDismissed && $0.transitionCoordinator == nil }
        }
        try await Task.sleep(for: .milliseconds(800))
        window.layoutIfNeeded()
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

@MainActor
private func chain(_ window: UIWindow) -> [UIViewController] {
    var found: [UIViewController] = []
    var next = window.rootViewController
    while let controller = next {
        found.append(controller)
        next = controller.presentedViewController
    }
    return found
}

private struct ItemHost: View {
    @ObservedObject var model: Gate1AppModel
    let coordinator: Build23SharingCoordinator

    var body: some View {
        NavigationStack { ExperienceItemDetailScreen() }
            .environmentObject(model)
            .environmentObject(coordinator)
    }
}

private struct SheetHost<Sheet: View>: View {
    @ViewBuilder let sheet: () -> Sheet
    @State private var shown = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Now Playing (behind the sheet)").font(.title)
            Spacer()
        }
        .padding(.top, 80)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        .sheet(isPresented: $shown) { sheet() }
        .onAppear { shown = true }
    }
}
