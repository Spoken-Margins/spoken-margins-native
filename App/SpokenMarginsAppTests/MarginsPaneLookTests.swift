@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway look at the player on its side and the Margins pane (#5623), never merge. It draws the real screens into the
/// test log as PNGs, so a session that may not boot a simulator can look at them. Each picture is printed as base64 lines
/// `SMSHOT <name> <i>/<n> <data>`, with `SMNODE` lines giving the frames of the pill, the lane, the column and the rows.
@MainActor
final class MarginsPaneLookTests: XCTestCase {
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
        "playback.columnPillLane", "playback.pillLane", "playback.nextMargin.pill", "playback.marginsOff.pill",
        "playback.secondListen.pill", "playback.splitColumn", "playback.splitColumn.title", "playback.margins.count",
        "playback.margins.empty", "playback.margins.filter", "playback.margins.autoplay", "playback.margins.collection.button",
        "playback.play.button", "playback.interject.button", "playback.controls", "margins.screen", "arrival.welcome",
    ]

    func testLookAtThePlayerOnItsSideAndTheMarginsPane() async throws {
        let scenes: [(name: String, size: UIContentSizeCategory, sideways: Bool, pane: String?, margins: Bool)] = [
            ("land-timeline-std", .large, true, "playback.timeline.button", true),
            ("land-margins-std", .large, true, "playback.margins.button", true),
            ("land-margins-empty-std", .large, true, "playback.margins.button", false),
            ("land-now-std", .large, true, nil, true),
            ("land-margins-ax5", .accessibilityExtraExtraExtraLarge, true, "playback.margins.button", true),
            ("land-timeline-ax5", .accessibilityExtraExtraExtraLarge, true, "playback.timeline.button", true),
            ("port-margins-ax5", .accessibilityExtraExtraExtraLarge, false, "playback.margins.button", true),
            ("port-margins-std", .large, false, "playback.margins.button", true),
            ("port-timeline-std", .large, false, "playback.timeline.button", true),
        ]
        for scene in scenes {
            let model = makePodcastModel(withMargins: scene.margins)
            let tree = try mount(AnyView(PlaybackScreen().environmentObject(model)
                .environmentObject(Build23SharingCoordinator(model: model))), size: scene.size, sideways: scene.sideways)
            defer { tree.close() }
            _ = try await tree.waitForNode("the switch in \(scene.name)") { $0.identifier == "playback.margins.button" }
            if let pane = scene.pane {
                XCTAssertTrue(tree.activate { $0.identifier == pane }, "\(scene.name): \(pane) took no tap")
            }
            try await Task.sleep(for: .milliseconds(1_200))
            tree.window.layoutIfNeeded()
            dumpNodes(scene.name, tree)
            shot(scene.name, tree.window)
        }
        // The friend's arrival preview (audit on eda0757, finding 2): the screen's own height, then a tall window that
        // draws the whole scroll, so the chips and the rows show.
        for (label, size) in [("std", UIContentSizeCategory.large), ("ax5", .accessibilityExtraExtraExtraLarge)] {
            for tall in [false, true] {
                let name = "arrival-\(label)" + (tall ? "-full" : "")
                let model = makePodcastModel(withMargins: true)
                let arrival = try mount(AnyView(MarginsArrivalPreviewView().environmentObject(model)),
                                        size: size, sideways: false, height: tall ? 2_600 : nil)
                defer { arrival.close() }
                _ = try await arrival.waitForNode("the arrival's welcome") { $0.identifier == "arrival.welcome" }
                try await Task.sleep(for: .milliseconds(800))
                arrival.window.layoutIfNeeded()
                dumpNodes(name, arrival)
                shot(name, arrival.window)
            }
        }
    }

    // MARK: - Model

    private func makePodcastModel(withMargins: Bool) -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("margins-look-\(UUID().uuidString).sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        var item = ItemDetailState(id: "look-podcast", title: "The long road to a chapter that names itself", text: "")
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
        let records = [(1, 1_300_000, "So true, and the next bit is better."), (2, 1_900_000, "I disagree here.")].map { index, ms, words in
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

    private func mount(_ view: AnyView, size: UIContentSizeCategory, sideways: Bool, height: CGFloat? = nil) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let bounds = scene.screen.bounds
        window.frame = sideways ? CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width) : bounds
        if let height { window.frame.size.height = height }
        window.overrideUserInterfaceStyle = .dark
        window.traitOverrides.preferredContentSizeCategory = size
        if sideways { window.traitOverrides.verticalSizeClass = .compact }
        let root = view
            .environment(\.dynamicTypeSize, DynamicTypeSize(size) ?? .large)
            .environment(\.verticalSizeClass, sideways ? .compact : .regular)
        window.rootViewController = UIHostingController(rootView: root)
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
            if Self.watched.contains(id) || id.hasPrefix("margins.") || id.hasPrefix("arrival.") {
                print("SMNODE \(name) \(id) \"\(node.label ?? "")\" \(node.frame)")
            }
        }
    }
}
