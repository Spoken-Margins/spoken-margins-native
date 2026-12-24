@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway look for PR #6563 (do not merge): the player with a friend's card floating over Now, drawn in six window
/// shapes, printed as `SMSHOT` base64 chunks and `SMNODE` frames for the worker to read.
@MainActor
final class FloatingCardsLookTests: XCTestCase {
    private static var automationWasEnabled: Int32?

    override class func setUp() {
        super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override class func tearDown() {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        super.tearDown()
    }

    func testLook1IPhone17UprightLarge() async throws { try await look("p17-large", CGSize(width: 402, height: 874), .large) }
    func testLook2IPhone17UprightAX5() async throws { try await look("p17-ax5", CGSize(width: 402, height: 874), .accessibility5) }
    func testLook3IPhoneSEUprightAX5() async throws { try await look("se-ax5", CGSize(width: 375, height: 667), .accessibility5) }
    func testLook4ShortWindowAX5() async throws { try await look("short-ax5", CGSize(width: 375, height: 560), .accessibility5) }
    func testLook5IPhoneSELandscapeAX5() async throws { try await look("se-land-ax5", CGSize(width: 667, height: 375), .accessibility5) }
    func testLook6IPhone17LandscapeAX3() async throws { try await look("p17-land-ax3", CGSize(width: 874, height: 402), .accessibility3) }

    func testLook7ArticleBackToPlayingIPhone17Large() async throws { try await look("band-p17-large", CGSize(width: 402, height: 874), .large, article: true) }
    func testLook8ArticleBackToPlayingIPhone17AX3() async throws { try await look("band-p17-ax3", CGSize(width: 402, height: 874), .accessibility3, article: true) }
    func testLook9ArticleBackToPlayingIPhoneSEAX5() async throws { try await look("band-se-ax5", CGSize(width: 375, height: 667), .accessibility5, article: true) }
    func testLookAArticleBackToPlayingLandscapeAX3() async throws { try await look("band-p17-land-ax3", CGSize(width: 874, height: 402), .accessibility3, article: true) }

    private func look(_ name: String, _ size: CGSize, _ textSize: DynamicTypeSize, article: Bool = false) async throws {
        let model = makeModel()
        let nowScene = NowSceneController()
        if article { makeArticle(model) }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let sizeClass: UserInterfaceSizeClass = size.width > size.height ? .compact : .regular
        var stackRect = CGRect.zero
        let host = UIHostingController(rootView: AnyView(
            PlaybackScreen(nowScene: nowScene, floatingStackMoved: { stackRect = $0 }).environmentObject(model).environmentObject(Build23SharingCoordinator(model: model))
                .environment(\.dynamicTypeSize, textSize)
                .environment(\.verticalSizeClass, sizeClass)))
        host.traitOverrides.verticalSizeClass = sizeClass == .compact ? UIUserInterfaceSizeClass.compact : .regular
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        let tree = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
        defer { tree.close() }
        _ = try await tree.waitForNode("the card") { $0.identifier == "marginCard" }
        if article {
            try await pollUntil(timeout: .seconds(20)) { nowScene.state?.playingSentenceID != nil }
            var steady = 0
            try? await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
                if nowScene.state?.offersBackToPlaying != true { nowScene.listenerScrolled() }
                steady = tree.nodes().contains { $0.identifier == "playback.now.passage.back" } ? steady + 1 : 0
                return steady >= 5
            }
        }
        try await Task.sleep(for: .milliseconds(1500))
        for node in tree.nodes() {
            guard let id = node.identifier, ["marginCard", "playback.floatingCards", "playback.controls", "playback.title", "importedCommentary.autoPlay",
                  "importedCommentary.listen", "importedCommentary.dismiss", "playback.play.button", "playback.now.button",
                  "playback.splitColumn", "playback.now.passage.back"].contains(id) || id.hasPrefix("playback.now.margin.") else { continue }
            print("SMNODE \(name) \(id) \(node.frame)")
        }
        print("SMNODE \(name) stack \(stackRect)")
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let data = try XCTUnwrap(image.pngData()).base64EncodedString()
        let chunks = stride(from: 0, to: data.count, by: 8000).map { start -> String in
            let from = data.index(data.startIndex, offsetBy: start)
            let to = data.index(from, offsetBy: min(8000, data.count - start))
            return String(data[from..<to])
        }
        for (index, chunk) in chunks.enumerated() {
            print("SMSHOT \(name) \(index + 1)/\(chunks.count) \(chunk)")
            fflush(stdout)
        }
    }

    private func makeArticle(_ model: Gate1AppModel) {
        let text = (1...60).map { "Sentence number \($0) of a long article that keeps going." }.joined(separator: " ")
        let old = model.selectedItem
        let item = ItemDetailState(id: old.id, title: "A long article", text: text)
        model.selectedItem = item.includingTimelineSource(nil)
        model.selectedItem.importedCommentaryLayers = old.importedCommentaryLayers
        model.selectedItem.importedCommentaryInterjections = old.importedCommentaryInterjections
        var snapshot = SessionSnapshot()
        snapshot.itemId = item.id
        snapshot.targetType = TargetType.itemTextTTS.rawValue
        snapshot.status = .paused
        snapshot.currentTextStart = text.count / 2
        model.snapshot = snapshot
    }

    private func makeModel() -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("floating-look-\(UUID().uuidString).sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        var item = ItemDetailState(id: "floating-look", title: "The harbour trust and the three winters survey", text: "")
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
        let layer = ImportedCommentaryLayer(id: "look-friend", itemId: model.selectedItem.id,
            packageDigest: "digest-\(UUID().uuidString)", packageId: "package",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "The harbour trust and the three winters survey"),
            displayLabel: "Samantha", importedAt: Date(), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: false, revealMode: .companion)
        let records = (0..<4).map { index in
            ImportedCommentaryInterjection(id: "look-friend-\(index)", layerId: layer.id, packageScopedId: "look-friend-\(index)",
                createdAt: Date(), anchorEvidence: PortableAnchorEvidence(anchorType: .media),
                approvedTranscript: "Margin \(index + 1): the harbour trust paid for this survey.", audioPath: nil,
                audioDurationMs: 2_000,
                resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified,
                                                     localMediaTimeMs: 1_170_000 + index * 10_000, confidence: 1))
        }
        model.selectedItem.importedCommentaryLayers = [layer]
        model.selectedItem.importedCommentaryInterjections = [layer.id: records]
        model.sharedMarginRows = records.map { SharedMarginRow(interjection: $0, layer: layer, itemTitle: "The harbour trust") }
        model.playbackOpening.requestNow(itemId: model.selectedItem.id)
        model.pendingImportedCommentary = ImportedCommentaryPrompt(layer: layer, interjection: records[3], index: 4, count: 4)
        return model
    }
}
