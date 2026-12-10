@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway look at the player on its side after the column plan (#5623 Design of 12-10), never merge. It draws the real screens into the
/// test log as PNGs, so a session that may not boot a simulator can look at them. Each picture is printed as base64 lines
/// `SMSHOT <name> <i>/<n> <data>`, with `SMNODE` lines giving the frames of the pill, the lane, the column and the rows.
@MainActor
final class SplitColumnLookTests: XCTestCase {
    private static var automationWasEnabled: Int32?

    override class func setUp() {
        super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override class func tearDown() {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        super.tearDown()
    }

    private static let watched = [
        "playback.columnPillLane", "playback.nextMargin.pill", "playback.splitColumn", "playback.splitColumn.title",
        "playback.showTitle", "playback.splitNowRow", "playback.rate.button", "playback.export.button",
        "playback.markComplete.button", "playback.shareMargins.button", "playback.paneMenu.button",
        "playback.skim.backward.button", "playback.skim.forward.button", "playback.nextChapter.button",
        "playback.play.button", "playback.back.button", "playback.forward.button", "playback.interject.button",
        "playback.write.button", "playback.progress.label", "playback.timeLeft.label", "playback.scrubber",
        "playback.now.button", "playback.timeline.button", "playback.margins.button", "margins.screen", "timeline.screen",
        "playback.home.button", "playback.options.button",
    ]

    func testLookAtTheSplitColumn() async throws {
        let se = CGSize(width: 667, height: 375), i17 = CGSize(width: 874, height: 402)
        let ax5 = UIContentSizeCategory.accessibilityExtraExtraExtraLarge, ax3 = UIContentSizeCategory.accessibilityExtraLarge
        let scenes: [(name: String, window: CGSize, size: UIContentSizeCategory, pane: String?, fraction: Double)] = [
            ("se-now-std", se, .large, nil, 0.33),
            ("se-now-std-86", se, .large, nil, 0.86),
            ("se-now-ax3-86", se, ax3, nil, 0.86),
            ("se-now-ax5-86", se, ax5, nil, 0.86),
            ("se-timeline-std", se, .large, "playback.timeline.button", 0.33),
            ("se-margins-ax5", se, ax5, "playback.margins.button", 0.33),
            ("i17-now-std", i17, .large, nil, 0.33),
            ("i17-now-std-86", i17, .large, nil, 0.86),
            ("i17-margins-ax5", i17, ax5, "playback.margins.button", 0.33),
            ("i17-timeline-ax5", i17, ax5, "playback.timeline.button", 0.33),
            ("i17-margins-std", i17, .large, "playback.margins.button", 0.33),
        ]
        for scene in scenes {
            let model = makePodcastModel(withMargins: true, fraction: scene.fraction)
            let tree = try mount(AnyView(PlaybackScreen().environmentObject(model)
                .environmentObject(Build23SharingCoordinator(model: model))), size: scene.size, window: scene.window)
            defer { tree.close() }
            _ = try await tree.waitForNode("the switch in \(scene.name)") { $0.identifier == "playback.margins.button" }
            if let pane = scene.pane {
                XCTAssertTrue(tree.activate { $0.identifier == pane }, "\(scene.name): \(pane) took no tap")
            }
            try await Task.sleep(for: .milliseconds(1_500))
            tree.window.layoutIfNeeded()
            dumpNodes(scene.name, tree)
            shot(scene.name, tree.window)
        }
    }

    // MARK: - Model

    private func makePodcastModel(withMargins: Bool, fraction: Double) -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("margins-look-\(UUID().uuidString).sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        var item = ItemDetailState(id: "look-podcast", title: "The long road to a better argument, and what it takes to change a mind", text: "")
        item.isNativeAudio = true
        item.mediaDurationMs = 3_600_000
        model.selectedItem = item.includingTimelineSource(nil)
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.transcriptBackedMedia.rawValue
        snapshot.status = .paused
        snapshot.currentMediaTimeMs = Int(3_600_000 * fraction)
        snapshot.currentPlaybackDurationMs = 3_600_000
        model.snapshot = snapshot
        model.libraryItems = [LibraryItemRow(id: item.id, title: item.title, status: "Ready", canDelete: true,
                                             mediaType: "podcast", hasNativeAudio: true,
                                             sourceTitle: "Conversations With People Who Think Carefully")]
        guard withMargins else { return model }
        let itemID = model.selectedItem.id
        model.selectedItem.interjections = [Interjection(
            id: "look-own", itemId: itemID, sessionId: "look-session", targetType: .item, targetId: itemID,
            createdAt: Date(timeIntervalSince1970: 100), roughPercent: 3,
            anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: 109_000),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed",
            transcript: "This is where the argument turns, and I want to hear it again.",
            cleanedTranscript: nil, displayText: nil, status: "active", captureKind: .written)]
        let layer = ImportedCommentaryLayer(id: "look-friend", itemId: itemID, packageDigest: "digest-\(UUID().uuidString)",
            packageId: "package", itemIdentity: SharedItemIdentity(itemType: .podcast, title: "An episode"),
            displayLabel: "Sam", importedAt: Date(), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: false, revealMode: .companion)
        let records = [(1, Int(3_600_000 * fraction) + 100_000, "So true, and the next bit is better."), (2, Int(3_600_000 * fraction) + 300_000, "I disagree here.")].map { index, ms, words in
            ImportedCommentaryInterjection(id: "look-friend-\(index)", layerId: layer.id, packageScopedId: "look-friend-\(index)",
                createdAt: Date(), anchorEvidence: PortableAnchorEvidence(anchorType: .media),
                approvedTranscript: words, audioPath: nil, audioDurationMs: 2_000,
                resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: ms, confidence: 1))
        }
        model.selectedItem.importedCommentaryLayers = [layer]
        model.selectedItem.importedCommentaryInterjections = [layer.id: records]
        return model
    }

    // MARK: - Drawing

    private func mount(_ view: AnyView, size: UIContentSizeCategory, window frameSize: CGSize) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: frameSize)
        window.overrideUserInterfaceStyle = .dark
        window.traitOverrides.preferredContentSizeCategory = size
        window.traitOverrides.verticalSizeClass = .compact
        let root = view
            .environment(\.dynamicTypeSize, DynamicTypeSize(size) ?? .large)
            .environment(\.verticalSizeClass, .compact)
        let host = UIHostingController(rootView: root)
        host.safeAreaRegions = []
        window.rootViewController = host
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

    private func dumpNodes(_ name: String, _ mounted: MountedTree) {
        print("SMNODE \(name) window=\(mounted.window.bounds)")
        for node in mounted.nodes() {
            let id = node.identifier ?? ""
            if Self.watched.contains(id) {
                print("SMNODE \(name) \(id) \"\(node.label ?? "")\" \(node.frame)")
            }
        }
    }
}
