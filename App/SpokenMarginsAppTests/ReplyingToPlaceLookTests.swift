@testable import SessionKit
@testable import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#5453): draws the two sheets with a "Replying to" section after a replay. Two passes of
/// "Tides" each hold a voice Margin "ij-002" with no words, at 1:03 and at 1:58. Sam answered the first one; the
/// listener answered Sam's own Margin (placed by a best guess at 21:03) on the replay. Each picture is printed into the
/// test log as base64 lines `SMSHOT <name> <i>/<n> <data>`, with `SMNODE` lines for labels.
@MainActor
final class ReplyingToPlaceLookTests: XCTestCase {
    func testBothReplyingToSheets() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let model = try makeModel()
        model.refreshMarginRows()
        print("SMNODE rows own=\(model.marginRows.map(\.id)) shared=\(model.sharedMarginRows.map(\.interjection.id))")
        let samReply = try XCTUnwrap(model.sharedMarginRows.first { $0.interjection.id == "sam-reply" })
        let ownReply = try XCTUnwrap(model.marginRows.first { $0.interjection.id == "ij-003" })
        let sheets: [(String, AnyView)] = [
            ("shared-reply", AnyView(SharedMarginDetailView(row: samReply))),
            ("own-reply", AnyView(NavigationStack { ExperienceMarginDetailView(row: ownReply) })),
        ]
        for (name, sheet) in sheets {
            for size in [ContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
                let mounted = try mount(sheet.environmentObject(model), size: size)
                defer { mounted.close() }
                _ = try await mounted.waitForNode("the Replying to section") { $0.identifier == "margin.parentContext.text" }
                try await Task.sleep(for: .milliseconds(1500))
                mounted.window.layoutIfNeeded()
                let shotName = "\(name)-\(size == .large ? "default" : "ax3")"
                for node in mounted.nodes() where !(node.label ?? "").isEmpty || node.identifier == "margin.parentContext.text" {
                    print("SMNODE \(shotName) \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
                }
                shot(shotName, mounted.window)
            }
        }
    }

    private static let when = Date(timeIntervalSince1970: 1_790_000_000)

    private func makeModel() throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let identity = SharedItemIdentity(itemType: .podcast, canonicalURL: "https://example.com/tides.mp3", title: "Tides", durationMs: 1_800_000)
        try store.saveItem(Item(
            id: "look-ep", title: "Tides", mediaType: "podcast", text: nil, externalReference: identity.canonicalURL, status: "ready"))
        let sam = ImportedCommentaryLayer(
            id: "layer-sam", itemId: "look-ep", packageDigest: String(repeating: "c", count: 64), packageId: "package-sam",
            itemIdentity: identity, displayLabel: "Sam", importedAt: Self.when.addingTimeInterval(3_600),
            sourceResolutionStatus: .resolved, isEnabled: true, isMuted: false)
        try store.saveImportedCommentaryLayer(sam)
        let samRoot = ImportedCommentaryInterjection(
            id: "sam-root", layerId: "layer-sam", packageScopedId: "sam-root", createdAt: Self.when,
            anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 1_263_000),
            approvedTranscript: "This is where the whole argument turns.",
            resolution: ImportedAnchorResolution(evidenceClass: .mapInterpolated, localMediaTimeMs: 1_263_000, confidence: 0.6))
        try store.saveImportedCommentaryInterjection(samRoot)
        var passes: [MarginPacketIdentity] = []
        for (index, (session, ms)) in [("look-pass-1", 63_000), ("look-pass-2", 118_000)].enumerated() {
            let start = Self.when.addingTimeInterval(Double(index) * 1_000)
            try store.saveSession(Session(
                id: session, itemId: "look-ep", createdAt: start, updatedAt: start, status: "completed", phase: .itemPlayback,
                currentTargetType: .transcriptBackedMedia, currentTargetId: "look-ep", position: Position(), completionPercent: 100, playbackRate: 1))
            let shared = MarginPacketIdentity(packageDigest: String(repeating: index == 0 ? "a" : "b", count: 64), packageScopedId: "ij-002")
            passes.append(shared)
            try store.saveInterjection(Interjection(
                id: "ij-002", itemId: "look-ep", sessionId: session, targetType: .item, targetId: "look-ep",
                createdAt: start.addingTimeInterval(Double(ms) / 1_000), roughPercent: 5,
                anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: ms),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "", cleanedTranscript: nil,
                displayText: nil, status: "active").recordingShare(as: shared))
        }
        try store.saveImportedCommentaryInterjection(ImportedCommentaryInterjection(
            id: "sam-reply", layerId: "layer-sam", packageScopedId: "sam-reply", createdAt: Self.when.addingTimeInterval(3_000),
            anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: 64_000),
            approvedTranscript: "Yes, and the host says it again later.",
            resolution: ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: 64_000, confidence: 1),
            replyLinks: [MarginReplyLink.replying(to: passes[0], parentConversationId: nil)]))
        try store.saveInterjection(Interjection(
            id: "ij-003", itemId: "look-ep", sessionId: "look-pass-2", targetType: .item, targetId: "look-ep",
            createdAt: Self.when.addingTimeInterval(4_000), roughPercent: 70,
            anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: 1_265_000),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "I'm not sure it does.",
            cleanedTranscript: nil, displayText: "I'm not sure it does.", status: "active", captureKind: .written
        ).answering(samRoot, in: sam))
        return model
    }

    private func mount(_ view: some View, size: ContentSizeCategory) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        var frame = scene.screen.bounds
        frame.size.height = 2400
        window.frame = frame
        window.traitOverrides.preferredContentSizeCategory = UIContentSizeCategory(size)
        window.rootViewController = UIHostingController(rootView: view.environment(\.sizeCategory, size))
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
