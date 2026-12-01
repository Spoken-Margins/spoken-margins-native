@testable import SessionKit
@testable import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#5400): draws the item screen for an article holding a friend's Margins in the Test Desk's
/// two link shapes from #5351, plus the case where nothing can play. Each picture is printed into the test log as base64
/// lines `SMSHOT <name> <i>/<n> <data>`, with `SMNODE` lines for the friend intro's labels.
///
/// - `written-placed`: link 1, one written Margin, placed in the article's text (what main does since #5446).
/// - `voice-unplaced-written-placed`: link 2, a voice Margin that couldn't be placed plus a placed written Margin.
/// - `written-unplaced`: one written Margin that couldn't be placed, so nothing plays.
@MainActor
final class FriendIntroArticleLookTests: XCTestCase {
    private let when = Date(timeIntervalSince1970: 1_790_000_000)
    private let text = "The listening economy is changing. Podcasts are now read aloud by phones. Margins let friends leave notes at a moment."

    func testFriendIntroOnAnArticle() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let model = try makeModel()
        let coordinator = Build23SharingCoordinator(model: model)
        for name in ["written-placed", "voice-unplaced-written-placed", "written-unplaced"] {
            model.openItem(id: name)
            print("SMNODE \(name) newSharedMargins=\(model.newSharedMargins(itemId: name).map(\.interjection.id)) noun=\(model.selectedItem.sourceNoun.inSentence)")
            let mounted = try mount(AnyView(ExperienceItemDetailScreen().environmentObject(model).environmentObject(coordinator)))
            defer { mounted.close() }
            _ = try? await mounted.waitForNode("\(name) friend section") { ($0.label ?? "").contains("From") || ($0.label ?? "").contains("Ana") }
            try await Task.sleep(for: .milliseconds(2000))
            mounted.window.layoutIfNeeded()
            for node in mounted.nodes() where !(node.label ?? "").isEmpty && node.frame.minY < 2_000 {
                print("SMNODE \(name) \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
            }
            shot(name, mounted.window)
        }
    }

    private func makeModel() throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        let quote = "Podcasts are now read aloud by phones."
        let quoteStart = (text as NSString).range(of: quote).location
        let written = { (id: String, layer: String, placed: Bool) in
            ImportedCommentaryInterjection(
                id: id, layerId: layer, packageScopedId: id, createdAt: self.when,
                anchorEvidence: placed
                    ? PortableAnchorEvidence(anchorType: .text, startChar: quoteStart, endChar: quoteStart + quote.count, exactText: quote)
                    : PortableAnchorEvidence(anchorType: .text, startChar: 900, endChar: 900),
                approvedTranscript: "I'd never thought of a phone as a narrator.",
                resolution: placed
                    ? ImportedAnchorResolution(evidenceClass: .articleTextVerified, localStartChar: quoteStart, localEndChar: quoteStart + quote.count, confidence: 1)
                    : ImportedAnchorResolution(evidenceClass: .unresolved))
        }
        let voice = { (id: String, layer: String) in
            ImportedCommentaryInterjection(
                id: id, layerId: layer, packageScopedId: id, createdAt: self.when.addingTimeInterval(1),
                anchorEvidence: PortableAnchorEvidence(anchorType: .text, startChar: 900, endChar: 900),
                approvedTranscript: "This bit is the whole point.", audioPath: "ImportedCommentary/\(id).m4a", audioDurationMs: 6_000,
                resolution: ImportedAnchorResolution(evidenceClass: .unresolved))
        }
        let shapes: [(String, [(String) -> ImportedCommentaryInterjection])] = [
            ("written-placed", [{ written("w", $0, true) }]),
            ("voice-unplaced-written-placed", [{ voice("v", $0) }, { written("w", $0, true) }]),
            ("written-unplaced", [{ written("w", $0, false) }]),
        ]
        for (id, makers) in shapes {
            try store.saveItem(Item(id: id, title: "The Listening Economy", mediaType: "article", text: text, externalReference: nil, status: "ready"))
            var layer = ImportedCommentaryLayer(
                id: "layer-\(id)", itemId: id, packageDigest: "digest-\(id)", packageId: "package-\(id)",
                itemIdentity: SharedItemIdentity(itemType: .text, title: "The Listening Economy", durationMs: nil),
                displayLabel: "Ana", importedAt: when, sourceResolutionStatus: .resolved, isEnabled: true)
            layer.resolvedRecipientEditionSHA256 = "edition"
            // Record ids are unique across the Library, so each item's copies get their own.
            _ = try store.importCommentaryLayer(layer, interjections: makers.map { $0("layer-\(id)") }.map { record in
                ImportedCommentaryInterjection(
                    id: "\(id)-\(record.id)", layerId: record.layerId, packageScopedId: record.packageScopedId, createdAt: record.createdAt,
                    anchorEvidence: record.anchorEvidence, approvedTranscript: record.approvedTranscript, audioPath: record.audioPath,
                    audioDurationMs: record.audioDurationMs, resolution: record.resolution)
            })
        }
        model.refreshMarginRows()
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
