import SessionKit
import SwiftUI
import XCTest
@testable import SpokenMarginsApp

/// Screens whose content comes from their own watcher show it once the watcher has run (#6255).
///
/// A `Group`'s modifiers go to its children, and a `Group` whose only children are hidden `if`s has none, so a `.task`,
/// `.onAppear` or `.onChange` on it never runs. When that watcher is what fills the `if`, the content never comes: the
/// week card's fault (#5630), found again by `scripts/tests/test_swiftui_watchers_on_conditional.py` in four screens. The
/// Timeline clip picture's test is in `TimelineClipPictureTests`, the notes folder's in `MarginOutputCoordinatorTests`.
@MainActor
final class WatchersOnHiddenContentTests: XCTestCase {
    private var mounted: [UIWindow] = []
    private var previousKeyWindow: UIWindow?
    private var model: Gate1AppModel?

    override func tearDown() async throws {
        model?.pause()
        for window in mounted {
            window.isHidden = true
            window.rootViewController = nil
        }
        previousKeyWindow?.makeKeyAndVisible()
        mounted = []
        model = nil
        try await super.tearDown()
    }

    /// The podcast arrival's "Follow <show>?" card: its offer is asked for by a watcher that is always
    /// mounted beside it (#7112), so the card comes. On the old `Group` around the hidden card the offer was never asked for.
    func testTheArrivalFollowCardComesWhenTheItemOffersAShow() async throws {
        try await showTheArrivalFollowCard(size: .large)
    }

    /// The same at the largest text size: Follow and Not now stack and keep their words whole.
    func testTheArrivalFollowCardComesAtTheLargestTextSize() async throws {
        try await showTheArrivalFollowCard(size: .accessibility5)
    }

    /// The offer is spent when it is asked for, so it waits while another card holds the place, and comes once that is gone.
    func testTheArrivalFollowOfferWaitsForItsPlace() async throws {
        let model = try await makeModel()
        model.snapshot.phase = .finished
        let looked = Flag(), free = Flag(), asked = Flag()
        let follow = ArrivalFollowOffer()
        _ = try mount(AnyView(
            ArrivalFollowWatcher(follow: follow, placeIsFree: { looked.value = true; return free.value }, offer: {
                asked.value = true
                return nil
            }).environmentObject(model)))
        try await pollUntil { looked.value }
        XCTAssertFalse(asked.value, "asked for its offer while another card held the place")
        free.value = true
        try await pollUntil { asked.value }
        XCTAssertTrue(asked.value)
    }

    /// Mounts the place empty and with the card offered, waits for the card, and keeps a picture of both
    /// (`arrival-follow-<size>-none` and `-offered`) in the test's result, so the Test Desk can look at the real card's
    /// rows without a share link (#6286): no upload-free path reaches a followable arrival today (see #6255).
    private func showTheArrivalFollowCard(size: DynamicTypeSize) async throws {
        let model = try await makeModel()
        let asked = Flag()
        let show = SourceIdentity(id: "show", kind: .podcastFeed, canonicalURL: "https://example.com/feed.xml",
                                  host: "example.com", title: "A Show")
        let evidence = SourceCandidateEvidence(id: "show-candidate", source: show, evidenceURL: "https://example.com/feed.xml",
                                               relation: "podcast_feed", confidence: 1)
        model.snapshot.phase = .finished
        let none = try mount(AnyView(page(ArrivalFollowOffer(), offer: { nil }, size: size).environmentObject(model)))
        let offered = try mount(AnyView(page(ArrivalFollowOffer(), offer: {
            asked.value = true
            return evidence
        }, size: size).environmentObject(model)))

        try await pollUntil { asked.value && self.height(offered) > self.height(none) + 60 }
        XCTAssertTrue(asked.value, "the card's offer was asked for while the card was hidden")
        XCTAssertGreaterThan(height(offered), height(none) + 60, "\"Follow A Show?\" is drawn")
        keepPicture(of: none, named: "arrival-follow-\(size)-none")
        keepPicture(of: offered, named: "arrival-follow-\(size)-offered")
    }

    /// The card as the Now page holds it: in a 20-spacing stack, under a line above it, with the page's padding.
    private func page(
        _ follow: ArrivalFollowOffer, offer: @escaping @MainActor () async -> SourceCandidateEvidence?, size: DynamicTypeSize
    ) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("The line above")
            VStack(spacing: 0) {
                ArrivalFollowWatcher(follow: follow, placeIsFree: { true }, offer: offer)
                ArrivalFollowCard(follow: follow)
            }
            Text("The line below")
        }
        .padding(22)
        .frame(width: 393, alignment: .leading)
        .background(AppColors.listeningBackground)
        .dynamicTypeSize(size)
    }

    private func keepPicture(of controller: UIViewController, named name: String) {
        let size = controller.view.sizeThatFits(CGSize(width: 393, height: CGFloat.greatestFiniteMagnitude))
        controller.view.frame = CGRect(origin: .zero, size: size)
        controller.view.layoutIfNeeded()
        let picture = UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in
            controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: picture)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// The real `PinnedMarginCardView`: mounted with the slot free, then a friend's Margin waits for a tap, and VoiceOver
    /// is told. On the old `Group` the `onChange` was hung on nothing while the slot was free, and the card arrived
    /// already holding its key, so no change was seen and the first card went unsaid.
    func testTheFirstPinnedCardIsAnnouncedWhenTheSlotWasFree() async throws {
        let model = try await makeModel()
        let said = Said()
        let controller = try mount(AnyView(
            VStack(spacing: 0) { PinnedMarginCardView(announce: { said.lines.append($0) }) }
                .environmentObject(model)))
        controller.view.layoutIfNeeded() // drawn with the slot free before the card comes
        XCTAssertNil(model.pinnedMarginCard, "the slot starts free")
        XCTAssertTrue(said.lines.isEmpty)

        let layer = ImportedCommentaryLayer(
            id: "friend-layer", itemId: model.selectedItem.id, packageDigest: "digest-\(UUID().uuidString)", packageId: "package",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Source"), displayLabel: "Ben", importedAt: Date(),
            sourceResolutionStatus: .resolved, isEnabled: true, isMuted: true, revealMode: .companion)
        let margin = ImportedCommentaryInterjection(
            id: "friend-margin", layerId: layer.id, packageScopedId: "friend-margin", createdAt: Date(),
            anchorEvidence: PortableAnchorEvidence(anchorType: .media), approvedTranscript: "Listen to this part.",
            audioPath: nil, audioDurationMs: nil,
            resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 1_000, confidence: 1))
        model.pendingImportedCommentary = ImportedCommentaryPrompt(layer: layer, interjection: margin, index: 1, count: 1)
        XCTAssertEqual(model.pinnedMarginCard?.stage, .waitingForTap, "precondition: a card that waits for a tap")

        try await pollUntil { !said.lines.isEmpty }
        XCTAssertFalse(said.lines.isEmpty, "the first card is said to VoiceOver")
    }

    // MARK: - Helpers

    private final class Said {
        var lines: [String] = []
    }

    private final class Flag {
        var value = false
    }

    private func makeModel() async throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: "watchers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        try await pollUntil { model.store != nil }
        self.model = model
        return model
    }

    private func height(_ controller: UIViewController) -> CGFloat {
        controller.view.sizeThatFits(CGSize(width: 393, height: CGFloat.greatestFiniteMagnitude)).height
    }

    @discardableResult
    private func mount(_ view: AnyView) throws -> UIViewController {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        if previousKeyWindow == nil { previousKeyWindow = scene.windows.first { $0.isKeyWindow } }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        let controller = UIHostingController(rootView: view)
        controller.sizingOptions = .intrinsicContentSize
        window.rootViewController = controller
        window.makeKeyAndVisible()
        mounted.append(window)
        return controller
    }
}
