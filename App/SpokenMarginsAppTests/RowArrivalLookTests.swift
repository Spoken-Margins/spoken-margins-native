import AVFoundation
@testable import SessionKit
import SessionKitAudio
@testable import SessionKitPersistence
import SessionKitSharing
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#5704): ▶ on the Library row of a friend's never-started episode. Draws the Library row,
/// then the item page the row opens with the arrival preview over it, then presses the preview's Back. Pictures are
/// printed as `SMSHOT <name> <i>/<n> <base64>`, labels as `SMNODE`, model state as `SMSTATE`.
@MainActor
final class RowArrivalLookTests: XCTestCase {
    private static let firstUseVoiceKeys = [
        "supertonicTTSMigrationV1", "supertonicVoicePendingTermsV1", "ttsMode", "ttsVoiceSelection",
        SpokenMarginsTerms.acceptanceVersionKey, SpokenMarginsTerms.acceptanceDateKey
    ]
    private var priorDefaults: [String: Any] = [:]

    override func setUpWithError() throws {
        try super.setUpWithError()
        let defaults = UserDefaults.standard
        for key in Self.firstUseVoiceKeys {
            priorDefaults[key] = defaults.object(forKey: key)
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: "supertonicTTSMigrationV1")
        defaults.set(AppTTSVoiceSelection.system.rawValue, forKey: "ttsVoiceSelection")
        defaults.set("systemImmediate", forKey: "ttsMode")
    }

    override func tearDownWithError() throws {
        let defaults = UserDefaults.standard
        for key in Self.firstUseVoiceKeys {
            if let value = priorDefaults[key] { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
        }
        try super.tearDownWithError()
    }

    func testRowPlayOpensArrivalPreviewThenBackGoesHome() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let root = FileManager.default.temporaryDirectory.appending(path: "row-arrival-look-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let (model, store) = try makeModel(root: root)
        defer { model.endMarginMoment(); model.pause() }
        try model.refreshLibraryRows(store: store)
        let row = try XCTUnwrap(model.libraryItems.first { $0.id == "real-source" })
        model.openHome()
        state("before-tap", model)

        // 1. The Library, with the friend's episode row.
        do {
            let library = try mount(AnyView(
                ExperienceLibraryScreen(addSourceRoute: .constant(nil), scrollMemory: .constant(FollowingScrollMemory()), openCollection: .constant(nil))
                    .environmentObject(model)))
            defer { library.close() }
            _ = try await library.waitForNode("the episode row") { ($0.label ?? "").contains("Real source") }
            dumpNodes("library", library)
            shot("library", library.window)
        }

        // 2. The row's ▶, as the Library builds it.
        var offered: NewMarginsOfferRequest?
        LibraryItemRowFlows().row(
            row, in: .library, model: model, artworkURL: nil, queuedItemIds: [], mayShowLoaded: true,
            showsFinishedCheck: false, offer: { offered = $0 }, onOpen: {}
        ).onPlay()
        await model.settleItemOpen()
        state("after-row-play offered=\(offered == nil ? "nil" : "asked")", model)

        // 3. The item page the row opened, which presses Play and presents the preview.
        let coordinator = Build23SharingCoordinator(model: model)
        let page = try mount(AnyView(LookHost(model: model, coordinator: coordinator)))
        defer { page.close() }
        let ceiling = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < ceiling {
            if let presented = page.window.rootViewController?.presentedViewController, !presented.isBeingPresented { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let presented = page.window.rootViewController?.presentedViewController
        print("SMSTATE presented=\(presented.map { String(describing: type(of: $0)) } ?? "nil")")
        XCTAssertNotNil(presented, "the preview cover is presented over the item page")
        _ = try? await page.waitForNode("arrival.welcome") { $0.identifier == "arrival.welcome" }
        page.window.layoutIfNeeded()
        dumpNodes("preview", page)
        for id in ["arrival.screen", "arrival.welcome", "arrival.back"] {
            let node = page.nodes().first { $0.identifier == id }
            print("SMNODE find \(id) \(node == nil ? "MISSING" : "found \"\(node?.label ?? "")\"")")
        }
        state("preview-up", model)
        shot("preview", page.window)

        // 4. The preview's Back.
        let pressed = page.press { $0.identifier == "arrival.back" }
        print("SMSTATE back-pressed=\(pressed)")
        let homeCeiling = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < homeCeiling, model.screen != .home {
            try await Task.sleep(for: .milliseconds(50))
        }
        state("after-back", model)
        shot("after-back", page.window)
        XCTAssertTrue(pressed, "Back was pressed")
        XCTAssertEqual(model.screen, .home)
        XCTAssertNotEqual(model.snapshot.itemId, "real-source")
    }

    private func state(_ label: String, _ model: Gate1AppModel) {
        print("SMSTATE \(label) screen=\(model.screen) playing=\(model.snapshot.itemId ?? "nil") selected=\(model.selectedItem.id)")
    }

    private func dumpNodes(_ name: String, _ tree: MountedTree) {
        for node in tree.nodes() where !(node.label ?? "").isEmpty || !(node.identifier ?? "").isEmpty {
            print("SMNODE \(name) \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
        }
    }

    /// A native-media episode with one friend's spoken Margin at 0:01, never started (as SharedMarginHearingFixture).
    private func makeModel(root: URL) throws -> (Gate1AppModel, SQLiteSessionStore) {
        let sourceURL = try makeWAV(root: root, duration: 30)
        let voiceURL = try makeWAV(root: root, duration: 2)
        let db = root.appending(path: "library.sqlite")
        let routed = RoutedAudioPlaybackClient(speech: NoopAudioPlaybackClient(), media: AVPlayerStreamPlaybackClient())
        let model = Gate1AppModel(audioPlaybackClient: routed, databaseURLOverride: db)
        model.reviewPlaces = ReviewReturnPlaces(defaults: UserDefaults(suiteName: "row-arrival-look-\(UUID().uuidString)")!)
        model.resetAndSeed()
        let store = try SQLiteSessionStore(path: db.path)
        try store.seed(item: Item(id: "real-source", title: "Real source", mediaType: "audiobook", text: nil,
            externalReference: sourceURL.absoluteString, status: "ready", externalReferenceType: "audiobook",
            media: ItemMedia(sourceType: .nativeMediaFile, url: sourceURL.absoluteString, durationMs: 30_000, nativeMediaId: "source-audio")))
        let layer = ImportedCommentaryLayer(id: "received", itemId: "real-source", packageDigest: "digest-\(UUID().uuidString)", packageId: "package",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Source"),
            displayLabel: "Reviewer", importedAt: Date(), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: false, revealMode: .companion, senderId: nil)
        let record = ImportedCommentaryInterjection(id: "note", layerId: layer.id, packageScopedId: "note", createdAt: Date(),
            anchorEvidence: PortableAnchorEvidence(anchorType: .media),
            approvedTranscript: "Reviewed words", audioPath: voiceURL.path, audioDurationMs: 2_000,
            resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 1_000, confidence: 1))
        _ = try store.importCommentaryLayer(layer, interjections: [record])
        model.selectedItem.importedCommentaryLayers = [layer]
        model.selectedItem.importedCommentaryInterjections = [layer.id: [record]]
        return (model, store)
    }

    private func makeWAV(root: URL, duration: TimeInterval) throws -> URL {
        let url = root.appending(path: "\(UUID().uuidString).wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let frameCount = AVAudioFrameCount(44_100 * duration)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
        buffer.frameLength = frameCount
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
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

private struct LookHost: View {
    @ObservedObject var model: Gate1AppModel
    let coordinator: Build23SharingCoordinator

    var body: some View {
        NavigationStack { ExperienceItemDetailScreen() }
            .environmentObject(model)
            .environmentObject(coordinator)
    }
}
