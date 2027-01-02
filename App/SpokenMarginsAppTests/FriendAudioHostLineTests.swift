@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #7285: while a friend's Margins wait, the item screen names the host the audio comes from, before Play. These mount
/// the real item screen and read what it shows.
@MainActor
final class FriendAudioHostLineTests: XCTestCase {
    private var automationWas: Int32?

    override func setUp() {
        super.setUp()
        automationWas = AccessibilityAutomation.enable()
    }

    override func tearDown() {
        if let automationWas { AccessibilityAutomation.set(automationWas) }
        super.tearDown()
    }

    func testAFriendsEpisodeNamesItsAudioHostAtTheDefaultSize() async throws {
        try await namesTheHost(size: .large)
    }

    func testAFriendsEpisodeNamesItsAudioHostAtTheLargestSize() async throws {
        try await namesTheHost(size: .accessibilityExtraExtraExtraLarge)
    }

    /// An article has no audio address, so the screen claims nothing about a host.
    func testAFriendsArticleShowsNoHostLine() async throws {
        let (model, coordinator) = try openItemWithAFriend(audio: nil)
        let mounted = try mount(model: model, coordinator: coordinator, size: .large)
        defer { mounted.close() }
        _ = try await mounted.waitForNode("the sender line") { $0.identifier == "item.friendIntro.sender" }
        XCTAssertFalse(mounted.nodes().contains { $0.identifier == "item.friendIntro.audioHost" })
    }

    private func namesTheHost(size: UIContentSizeCategory) async throws {
        let host = "media.harbourstories-podcast-network.example"
        let (model, coordinator) = try openItemWithAFriend(audio: "https://\(host)/episodes/1.mp3")
        let mounted = try mount(model: model, coordinator: coordinator, size: size)
        defer { mounted.close() }
        let line = try await mounted.waitForNode("the audio host line") { $0.identifier == "item.friendIntro.audioHost" }
        XCTAssertEqual(line.label, "Audio from \(host), which sees when the app fetches it.")
        let frame = mounted.window.convert(line.frame, from: mounted.window.screen.coordinateSpace)
        XCTAssertGreaterThanOrEqual(frame.minX, -1, "the line starts on screen")
        XCTAssertLessThanOrEqual(frame.maxX, mounted.window.bounds.width + 1, "the line wraps, it is not cut at the side")
    }

    /// "item-pill" with one friend's Margin waiting, and `audio` as the item's own stream.
    private func openItemWithAFriend(audio: String?) throws -> (Gate1AppModel, Build23SharingCoordinator) {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        if let audio {
            var item = try XCTUnwrap(store.loadItem(id: "item-pill"))
            item.media = ItemMedia(sourceType: .remoteStream, url: audio, durationMs: 60_000)
            try store.saveItem(item)
        }
        let layer = ImportedCommentaryLayer(
            id: "ana", itemId: "item-pill", packageDigest: "digest-\(UUID().uuidString)", packageId: "package-ana",
            itemIdentity: SharedItemIdentity(itemType: .text, title: "Source"),
            displayLabel: "Ana", importedAt: Date(), sourceResolutionStatus: .resolved,
            isEnabled: true, isMuted: false, revealMode: .companion,
            senderId: UUID().uuidString.replacingOccurrences(of: "-", with: ""))
        let margin = ImportedCommentaryInterjection(
            id: "ana-note", layerId: "ana", packageScopedId: "ana-note", createdAt: Date(),
            anchorEvidence: PortableAnchorEvidence(anchorType: .media), approvedTranscript: "Ana's thought.",
            audioPath: nil, audioDurationMs: 2_000,
            resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 1_000, confidence: 1))
        _ = try store.importCommentaryLayer(layer, interjections: [margin])
        model.openItem(id: "item-pill")
        return (model, Build23SharingCoordinator(model: model))
    }

    private func mount(model: Gate1AppModel, coordinator: Build23SharingCoordinator, size: UIContentSizeCategory) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.traitOverrides.preferredContentSizeCategory = size
        let view = NavigationStack { ExperienceItemDetailScreen() }
            .environmentObject(model)
            .environmentObject(coordinator)
            .environment(\.dynamicTypeSize, DynamicTypeSize(size) ?? .large)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }
}
