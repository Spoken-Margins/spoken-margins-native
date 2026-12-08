@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway look at Share and ⋯ on the re-landed compact dock (#6013, #5987), never merge. It draws the real screens into the
/// test log as PNGs, so a session that may not boot a simulator can look at them. Each picture is printed as base64 lines
/// `SMSHOT <name> <i>/<n> <data>`, with `SMNODE` lines giving the frames of the pill, the lane, the column and the rows.
@MainActor
final class RelandShareLookTests: XCTestCase {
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
        "playback.play.button", "playback.shareMargins.button", "playback.paneMenu.button", "playback.interject.button", "playback.controls", "margins.screen", "arrival.welcome",
        "playback.now.button", "playback.timeline.button", "playback.margins.button",
    ]

    func testLookAtShareAndMoreOnTimelineAndMargins() async throws {
        let sizes: [(String, UIContentSizeCategory)] = [("std", .large), ("ax5", .accessibilityExtraExtraExtraLarge)]
        for sideways in [false, true] {
            for (sizeName, size) in sizes {
                for pane in ["timeline", "margins"] {
                    let name = "\(sideways ? "land" : "port")-\(pane)-\(sizeName)"
                    let model = makePodcastModel(withMargins: true)
                    let tree = try mount(AnyView(NavigationStack { PlaybackScreen() }.environmentObject(model)
                        .environmentObject(Build23SharingCoordinator(model: model))), size: size, sideways: sideways)
                    defer { tree.close() }
                    _ = try await tree.waitForNode("the switch in \(name)") { $0.identifier == "playback.margins.button" }
                    XCTAssertTrue(tree.activate { $0.identifier == "playback.\(pane).button" }, "\(name): no tap")
                    try await Task.sleep(for: .milliseconds(2_500))
                    tree.window.layoutIfNeeded()
                    dumpNodes(name, tree)
                    shot(name, tree.window)
                    if pane == "margins" && sizeName == "std" || !sideways && sizeName == "std" {
                        try await tapShare(name, tree, model)
                    }
                }
            }
        }
    }

    /// The audit's second point: the player opened from the app's own root (`Gate1RootView`, the type Build 39 crashed
    /// in), on Timeline and on Margins, where the toolbar's Share and ⋯ and the compact dock are built. The host app
    /// installs the iPhone stack limit at launch (#5995), so building past 1,008 KB of main stack faults here.
    func testRootPlayerOnTimelineAndMarginsUnderTheIPhoneStackLimit() async throws {
        print("SMNODE root stackGuard=\(IPhoneStackLimit.installedMainThreadGuard.map { "\($0.lower)..<\($0.upper)" } ?? "none")")
        for (sizeName, size) in [("std", UIContentSizeCategory.large), ("ax5", .accessibilityExtraExtraExtraLarge)] {
            let model = makePodcastModel(withMargins: true)
            model.screen = .playback
            let suite = "RelandShareLookTests-\(UUID().uuidString)"
            let guide = FirstRunGuideModel(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
            let drawer = CatalogDrawerModel(store: nil, subscriptions: { [] }, follow: { _ in "" })
            let tree = try mount(AnyView(Gate1RootView()
                .tint(AppColors.evergreen)
                .environmentObject(model).environmentObject(Build23SharingCoordinator(model: model))
                .environmentObject(drawer).environmentObject(guide).environment(\.firstRunGuide, guide)),
                size: size, sideways: false)
            defer { tree.close() }
            for pane in ["timeline", "margins"] {
                let name = "root-\(pane)-\(sizeName)"
                _ = try await tree.waitForNode("the switch in \(name)") { $0.identifier == "playback.margins.button" }
                XCTAssertTrue(tree.activate { $0.identifier == "playback.\(pane).button" }, "\(name): no tap")
                try await Task.sleep(for: .milliseconds(2_500))
                tree.window.layoutIfNeeded()
                print("SMNODE \(name) screen=\(model.screen)")
                dumpNodes(name, tree)
                shot(name, tree.window)
            }
            if sizeName == "std" {
                try await tapShare("root-margins-std", tree, model)
                model.isSharingInterjectionsPresented = false
                try await Task.sleep(for: .milliseconds(600))
            }
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
    }

    /// Taps Share and reports whether the Share Margins sheet opened. The split's Share is a plain button, which takes
    /// accessibilityActivate. The toolbar's refuses it hosted, and in v2 no UIControl sat in the hit-test chain at its
    /// centre, so this prints that chain and, failing a press, sends touchUpInside to any control whose frame holds the centre.
    private func tapShare(_ name: String, _ tree: MountedTree, _ model: Gate1AppModel) async throws {
        let isShare: (AccessibilityNode) -> Bool = { $0.identifier == "playback.shareMargins.button" }
        let node = try await tree.waitForNode("Share in \(name)", isShare)
        let centre = CGPoint(x: node.frame.midX, y: node.frame.midY)
        var chain: [String] = []
        var view = tree.window.hitTest(centre, with: nil)
        while let current = view, chain.count < 14 { chain.append(String(describing: type(of: current))); view = current.superview }
        print("SMNODE \(name) share hitchain=\(chain.joined(separator: ">"))")
        var how = tree.activate(isShare) ? "activate" : (tree.tap(isShare) ? "tap" : "none")
        if how == "none" {
            var controls: [UIControl] = []
            func walk(_ view: UIView) {
                if let control = view as? UIControl, !view.isHidden,
                   view.convert(view.bounds, to: tree.window).contains(centre) { controls.append(control) }
                view.subviews.forEach(walk)
            }
            walk(tree.window)
            print("SMNODE \(name) share controls=\(controls.map { String(describing: type(of: $0)) })")
            if let control = controls.last { control.sendActions(for: .touchUpInside); how = "deep:\(type(of: control))" }
        }
        var waited = 0
        while !model.isSharingInterjectionsPresented && waited < 30 { try await Task.sleep(for: .milliseconds(100)); waited += 1 }
        try await Task.sleep(for: .milliseconds(1_500))
        tree.window.layoutIfNeeded()
        let presented = tree.window.rootViewController?.presentedViewController
        print("SMNODE \(name) share how=\(how) sheetPresented=\(model.isSharingInterjectionsPresented) "
            + "presented=\(presented.map { String(describing: type(of: $0)) } ?? "none") "
            + "failure=\(model.diagnostics["recentFailure"] ?? "none")")
        shot("\(name)-aftershare", tree.window)
    }

    // MARK: - Model

    private func makePodcastModel(withMargins: Bool) -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory.appendingPathComponent("margins-look-\(UUID().uuidString).sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        // The item, a session and the own Margin are in the store too, so Share's item read finds them and opens the sheet.
        model.resetAndSeed()
        if let store = model.store {
            let when = Date(timeIntervalSince1970: 100)
            try? store.saveItem(Item(id: "look-podcast", title: "The long road to a chapter that names itself", mediaType: "text",
                                     text: "Words.", externalReference: nil, status: "ready"))
            try? store.saveSession(Session(
                id: "look-session", itemId: "look-podcast", createdAt: when, updatedAt: when, status: "in_progress",
                phase: .itemPlayback, currentTargetType: .itemTextTTS, currentTargetId: "look-podcast", position: Position(),
                completionPercent: 0, playbackRate: 1))
            try? store.saveInterjection(Interjection(
                id: "look-own", itemId: "look-podcast", sessionId: "look-session", targetType: .item, targetId: "look-podcast",
                createdAt: when, roughPercent: 3,
                anchor: Anchor(anchorType: .text, startChar: 0, endChar: 5, anchorBefore: "", anchorAfter: ""),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed",
                transcript: "This is where the argument turns, and I want to hear it again.",
                cleanedTranscript: nil, displayText: nil, status: "active", captureKind: .written))
        }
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

    private func mount(_ view: AnyView, size: UIContentSizeCategory, sideways: Bool) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let bounds = scene.screen.bounds
        window.frame = sideways ? CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width) : bounds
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
            if Self.watched.contains(id) || id.hasPrefix("margins.row.") || id.hasPrefix("margins.shared.row.") {
                print("SMNODE \(name) \(id) \"\(node.label ?? "")\" \(node.frame)")
            }
        }
    }
}
