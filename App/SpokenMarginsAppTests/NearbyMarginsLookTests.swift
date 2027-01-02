import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#7114): the whole player on a podcast with the listener's Margins and a friend's, on Now,
/// before and after a Margin passes. Pictures are printed as `SMSHOT <name> <i>/<n> <base64 jpeg>`, rows as `SMNODE`.
@MainActor
final class NearbyMarginsLookTests: XCTestCase {
    private var automationWasEnabled: Int32?

    override func setUp() async throws {
        try await super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override func tearDown() async throws {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        try await super.tearDown()
    }

    private static let phone = CGSize(width: 402, height: 874)
    private static let se = CGSize(width: 375, height: 667)

    func testPhoneUpright() async throws { try await look("17up", Self.phone, .large, .large) }
    func testPhoneSide() async throws { try await look("17side", Self.phone.turned, .large, .large) }
    func testSEUpright() async throws { try await look("seup", Self.se, .large, .large) }
    func testSESide() async throws { try await look("seside", Self.se.turned, .large, .large) }
    func testPhoneUprightLargest() async throws { try await look("17upAX", Self.phone, .accessibility5, .accessibilityExtraExtraExtraLarge) }
    func testPhoneSideLargest() async throws { try await look("17sideAX", Self.phone.turned, .accessibility5, .accessibilityExtraExtraExtraLarge) }
    func testSEUprightLargest() async throws { try await look("seupAX", Self.se, .accessibility5, .accessibilityExtraExtraExtraLarge) }
    func testSESideLargest() async throws { try await look("sesideAX", Self.se.turned, .accessibility5, .accessibilityExtraExtraExtraLarge) }

    func testTurningThePhoneMidVisit() async throws {
        let mounted = try mount(Self.phone, .large, .large)
        defer { mounted.tree.close() }
        try await open(mounted)
        mounted.model.snapshot.currentMediaTimeMs = 701_000
        try await settle(mounted)
        rows("turn-before", mounted)
        shot("turn-before", mounted.window)
        let turned = Self.phone.turned
        mounted.host.traitOverrides.verticalSizeClass = .compact
        mounted.host.rootView = Self.root(mounted.model, .large, .compact)
        mounted.window.frame = CGRect(origin: .zero, size: turned)
        try await settle(mounted)
        try await showNow(mounted)
        rows("turn-side", mounted)
        await scrollToRows(mounted)
        rows("turn-side-scrolled", mounted)
        shot("turn-side", mounted.window)
        mounted.host.traitOverrides.verticalSizeClass = .regular
        mounted.host.rootView = Self.root(mounted.model, .large, .regular)
        mounted.window.frame = CGRect(origin: .zero, size: Self.phone)
        try await settle(mounted)
        try await showNow(mounted)
        await scrollToRows(mounted)
        rows("turn-back", mounted)
        shot("turn-back", mounted.window)
    }

    private struct Mounted {
        let model: Gate1AppModel
        let window: UIWindow
        let host: UIHostingController<AnyView>
        let tree: MountedTree
    }

    private func look(_ name: String, _ size: CGSize, _ textSize: DynamicTypeSize, _ category: UIContentSizeCategory) async throws {
        let mounted = try mount(size, textSize, category)
        defer { mounted.tree.close() }
        try await open(mounted)
        await scrollToRows(mounted)
        rows("\(name)-before", mounted)
        shot("\(name)-before", mounted.window)
        mounted.model.snapshot.currentMediaTimeMs = 511_000
        try await settle(mounted)
        rows("\(name)-midpoint", mounted)
        mounted.model.snapshot.currentMediaTimeMs = 701_000
        try await settle(mounted)
        rows("\(name)-joined", mounted)
        shot("\(name)-joined", mounted.window)
        // Further down the page, a screenful at a time, so the joined row is seen too.
        for page in 1...3 {
            guard scrollFurther(mounted) else { break }
            try await settle(mounted)
            rows("\(name)-page\(page)", mounted)
            shot("\(name)-page\(page)", mounted.window)
        }
    }

    private static func root(_ model: Gate1AppModel, _ textSize: DynamicTypeSize, _ vertical: UserInterfaceSizeClass) -> AnyView {
        AnyView(PlaybackScreen().environmentObject(model).environmentObject(Build23SharingCoordinator(model: model))
            .environment(\.dynamicTypeSize, textSize)
            .environment(\.verticalSizeClass, vertical))
    }

    private func mount(_ size: CGSize, _ textSize: DynamicTypeSize, _ category: UIContentSizeCategory) throws -> Mounted {
        let model = makeModel(at: 509)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        let vertical: UserInterfaceSizeClass = size.width > size.height ? .compact : .regular
        let host = UIHostingController(rootView: Self.root(model, textSize, vertical))
        host.traitOverrides.preferredContentSizeCategory = category
        host.traitOverrides.verticalSizeClass = vertical == .compact ? .compact : .regular
        window.rootViewController = host
        window.makeKeyAndVisible()
        return Mounted(model: model, window: window, host: host,
                       tree: MountedTree(window: window, previousKeyWindow: previousKeyWindow))
    }

    private func rowNodes(_ mounted: Mounted) -> [AccessibilityNode] {
        mounted.tree.nodes().filter { $0.identifier?.hasPrefix("playback.now.margin.") == true }
    }

    private func showNow(_ mounted: Mounted) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline, rowNodes(mounted).isEmpty {
            _ = mounted.tree.activate { $0.identifier == "playback.now.button" }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertFalse(rowNodes(mounted).isEmpty, "no Nearby Margins rows: \(mounted.tree.nodes().compactMap(\.identifier))")
    }

    private func open(_ mounted: Mounted) async throws {
        try await Task.sleep(for: .seconds(1))
        try await showNow(mounted)
        try await Task.sleep(for: .seconds(ArrivalHoldLedger.openingWindow + 0.5)) // fixed-sleep ok: the product's window is a clock
        try await settle(mounted)
    }

    private func settle(_ mounted: Mounted) async throws {
        mounted.window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(1_200)) // fixed-sleep ok: a look, not a guard
    }

    private func pageScroll(_ mounted: Mounted) -> UIScrollView? {
        var found: [UIScrollView] = []
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView { found.append(scroll) }
            view.subviews.forEach(walk)
        }
        walk(mounted.window)
        return found.max { $0.contentSize.height < $1.contentSize.height }
    }

    private func scrollToRows(_ mounted: Mounted) async {
        guard let scroll = pageScroll(mounted), let first = rowNodes(mounted).map(\.frame).min(by: { $0.minY < $1.minY }) else { return }
        let top = scroll.convert(scroll.bounds, to: nil).minY + scroll.adjustedContentInset.top
        let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        let y = max(-scroll.adjustedContentInset.top, min(end, scroll.contentOffset.y + first.minY - top - 30))
        scroll.setContentOffset(CGPoint(x: 0, y: y), animated: false)
        try? await settle(mounted)
    }

    private func scrollFurther(_ mounted: Mounted) -> Bool {
        guard let scroll = pageScroll(mounted) else { return false }
        let visible = scroll.bounds.height - scroll.adjustedContentInset.top - scroll.adjustedContentInset.bottom
        let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        guard scroll.contentOffset.y < end - 1 else { return false }
        scroll.setContentOffset(CGPoint(x: 0, y: min(end, scroll.contentOffset.y + max(60, visible * 0.8))), animated: false)
        return true
    }

    private func rows(_ name: String, _ mounted: Mounted) {
        let scrolled = pageScroll(mounted)?.contentOffset.y ?? 0
        print("SMSTATE \(name) offset=\(scrolled) window=\(mounted.window.bounds.size)")
        for node in rowNodes(mounted) {
            let frame = node.frame
            // The page position, so a row's place can be compared across scrolls.
            print("SMNODE \(name) \(node.identifier ?? "-") x=\(Int(frame.minX)) pageY=\(Int(frame.minY + scrolled)) w=\(Int(frame.width)) h=\(Int(frame.height)) \"\(node.label ?? "")\"")
        }
        fflush(stdout)
    }

    private func shot(_ name: String, _ window: UIWindow) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.jpegData(compressionQuality: 0.6)?.base64EncodedString() else { return XCTFail("\(name): no JPEG") }
        let chunk = 8000
        let count = (data.count + chunk - 1) / chunk
        var start = data.startIndex
        for index in 1...count {
            let end = data.index(start, offsetBy: chunk, limitedBy: data.endIndex) ?? data.endIndex
            print("SMSHOT \(name) \(index)/\(count) \(data[start..<end])")
            start = end
        }
        fflush(stdout)
    }

    /// A podcast episode paused at `seconds`: the listener's Margins at 2:00, 5:00, 11:40 and 18:20, a friend's spoken
    /// Margins at 8:00 and 15:00. Made-up words throughout.
    private func makeModel(at seconds: Int) -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory
            .appendingPathComponent("nearby-look-\(UUID().uuidString).sqlite")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        var episode = ItemDetailState(id: "nearby-episode", title: "An episode", text: "")
        episode.isNativeAudio = true
        episode.mediaDurationMs = 3_600_000
        model.selectedItem = episode.includingTimelineSource(nil)
        let itemID = model.selectedItem.id
        var snapshot = SessionSnapshot()
        snapshot.itemId = itemID
        snapshot.targetType = TargetType.transcriptBackedMedia.rawValue
        snapshot.status = .paused
        snapshot.currentMediaTimeMs = seconds * 1_000
        snapshot.currentPlaybackDurationMs = 3_600_000
        model.snapshot = snapshot
        let own = [("a", 120, "The opening claim"), ("b", 300, "Check this number against the report later"),
                   ("d", 700, "Good example"), ("f", 1_100, "Disagree here")].map { id, place, words in
            Interjection(
                id: id, itemId: itemID, sessionId: "session", targetType: .item, targetId: itemID,
                createdAt: Date(timeIntervalSinceNow: -86_400), roughPercent: 3,
                anchor: Anchor(anchorType: .transcript, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "",
                               mediaTimeMs: place * 1_000),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: words,
                cleanedTranscript: nil, displayText: words, status: "active", captureKind: .written)
        }
        model.selectedItem.interjections = own
        model.marginRows = own.map { MarginRow(interjection: $0, itemTitle: "An episode", sessionDate: nil) }
        let layer = ImportedCommentaryLayer(id: "friend", itemId: itemID, packageDigest: "digest-\(UUID().uuidString)",
            packageId: "package", itemIdentity: SharedItemIdentity(itemType: .podcast, title: "An episode"),
            displayLabel: "Sam", importedAt: Date(), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: false, revealMode: .companion)
        let records = [("c", 480, "So true, I had not thought of it that way before"), ("e", 900, "This is the part I meant")].map { id, place, words in
            ImportedCommentaryInterjection(id: id, layerId: layer.id, packageScopedId: id,
                createdAt: Date(), anchorEvidence: PortableAnchorEvidence(anchorType: .media),
                approvedTranscript: words, audioPath: "\(id).m4a", audioDurationMs: 2_000,
                resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: place * 1_000, confidence: 1))
        }
        model.selectedItem.importedCommentaryLayers = [layer]
        model.selectedItem.importedCommentaryInterjections = [layer.id: records]
        model.sharedMarginRows = records.map { SharedMarginRow(interjection: $0, layer: layer, itemTitle: "An episode") }
        return model
    }
}

private extension CGSize {
    var turned: CGSize { CGSize(width: height, height: width) }
}
