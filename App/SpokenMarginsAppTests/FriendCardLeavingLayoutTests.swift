@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #6141: a friend's card that leaves the item screen while the listener is scrolled into it. The page kept its offset,
/// so at AX5 the screen landed on the Listening sessions, about 1,000 points below the next friend's card. These mount
/// the real item screen, scroll into a card, hide its sender ("Hide this sender", one of the ways a card goes) and read
/// what the screen shows.
@MainActor
final class FriendCardLeavingLayoutTests: XCTestCase {
    private var automationWas: Int32?
    private var hiddenSenders: [String] = []
    private var model: Gate1AppModel?

    override func setUp() {
        super.setUp()
        automationWas = AccessibilityAutomation.enable()
    }

    override func tearDown() {
        // The hidden list is the app's own file: leave it as it was found.
        for sender in hiddenSenders { model?.showSender(sender) }
        if let automationWas { AccessibilityAutomation.set(automationWas) }
        super.tearDown()
    }

    /// The report's case: two friends, scrolled into Ana's card at AX5, Ana's card goes; the screen shows Ben's card.
    func testAtAX5TheScreenLandsOnTheNextFriendsCard() async throws {
        try await hideAnaAtAX5(cardTopAboveTheScreen: 400)
    }

    /// The same with Ana's top only just hidden, under the navigation bar: the visible part starts below the bar.
    func testAtAX5ACardTopJustUnderTheBarStillLandsOnTheNextCard() async throws {
        try await hideAnaAtAX5(cardTopAboveTheScreen: 40)
    }

    /// The only friend's card goes at AX5: the screen shows where the cards were, the section that followed them at its
    /// top, not the same offset further down.
    func testAtAX5TheOnlyCardGoingShowsWhereTheCardsWere() async throws {
        let (model, coordinator) = try openItemWithFriends(["ana"])
        let mounted = try mount(model: model, coordinator: coordinator, size: .accessibilityExtraExtraExtraLarge)
        defer { mounted.close() }
        let scroll = try await pageScrollView(mounted)
        let ana = try await mounted.waitForNode("Ana's card") { $0.identifier == provenanceID("ana") }
        // The first thing drawn below Ana's card, whose last row is its About: it moves up into the cards' place.
        let nodes = windowNodes(mounted)
        let inCard = nodes.filter { $0.identifier?.hasPrefix("build23.imported.") == true || $0.label == FriendArrivalWords.aboutTitle }
        let cardBottom = try XCTUnwrap(inCard.map(\.frame.maxY).max())
        let next = try XCTUnwrap(nodes.filter { $0.frame.minY > cardBottom && key($0) != nil }.min { $0.frame.minY < $1.frame.minY },
                                 "something is drawn below the card")
        let nextKey = try XCTUnwrap(key(next))

        try await scrollContent(scroll, in: mounted, toTop: windowFrame(ana, in: mounted).minY - cardPadding + 400)
        try await hideSender(of: "ana", model: model, coordinator: coordinator)

        let after = try await settledNode(mounted, scroll, nextKey) { key($0) == nextKey }
        let shown = shownFrame(of: scroll, in: mounted.window)
        XCTAssertTrue(
            after.frame.minY >= shown.minY - 1 && after.frame.minY <= shown.minY + 120,
            "\(nextKey) heads the screen where the card was: its top at \(after.frame.minY), the shown part \(shown.minY)...\(shown.maxY)"
        )
    }

    /// One sender resent under another name, so their cards are Ana's above Ben's and Cy's below it. Scrolled into Ben's
    /// card at AX5, "Hide this sender" on Ana takes both: the page loses the height of the card above too, and the
    /// screen stays on Ben's card. (The cards come in save order, then by id: the ids sort in the order they are saved.)
    func testAtAX5ASendersCardAboveTheScreenGoingKeepsTheScreenOnTheCardBetween() async throws {
        let (model, coordinator) = try openItemWithFriends(["ana", "ben", "cy"], sameSender: ["ana", "cy"])
        let mounted = try mount(model: model, coordinator: coordinator, size: .accessibilityExtraExtraExtraLarge)
        defer { mounted.close() }
        let scroll = try await pageScrollView(mounted)
        let ben = try await mounted.waitForNode("Ben's card") { $0.identifier == provenanceID("ben") }
        try await scrollContent(scroll, in: mounted, toTop: windowFrame(ben, in: mounted).minY - cardPadding + 400)

        try await hideSender(of: "ana", alsoGone: ["cy"], model: model, coordinator: coordinator)

        let after = try await settledNode(mounted, scroll, "Ben's card") { $0.identifier == provenanceID("ben") }
        let shown = shownFrame(of: scroll, in: mounted.window)
        XCTAssertTrue(
            after.frame.minY >= shown.minY - 1 && after.frame.minY <= shown.minY + 120,
            "Ben's card heads the screen: its top at \(after.frame.minY), the shown part \(shown.minY)...\(shown.maxY)"
        )
    }

    /// At the default size, with Ana's top on screen just under the bar, the page stays put and Ben's card moves up into
    /// her card's place.
    func testAtTheDefaultSizeACardWhoseTopIsOnScreenLeavesThePageWhereItIs() async throws {
        let (model, coordinator) = try openItemWithFriends(["ana", "ben"])
        let mounted = try mount(model: model, coordinator: coordinator, size: .large)
        defer { mounted.close() }
        let scroll = try await pageScrollView(mounted)
        let ana = try await mounted.waitForNode("Ana's card") { $0.identifier == provenanceID("ana") }
        try await scrollContent(scroll, in: mounted, toTop: windowFrame(ana, in: mounted).minY - cardPadding - 30)
        let offset = scroll.contentOffset.y
        let anaTop = try XCTUnwrap(windowNode(mounted, provenanceID("ana"))).frame.minY
        let shownBefore = shownFrame(of: scroll, in: mounted.window)
        XCTAssertEqual(anaTop, shownBefore.minY + cardPadding + 30, accuracy: 2, "the page scrolled so Ana's card is 30 pt on screen")

        try await hideSender(of: "ana", model: model, coordinator: coordinator)

        let ben = try await settledNode(mounted, scroll, "Ben's card") { $0.identifier == provenanceID("ben") }
        let shown = shownFrame(of: scroll, in: mounted.window)
        XCTAssertTrue(shown.contains(CGPoint(x: ben.frame.midX, y: ben.frame.minY + 1)),
                      "Ben's card is on screen: its top at \(ben.frame.minY), the shown part \(shown.minY)...\(shown.maxY)")
        XCTAssertEqual(scroll.contentOffset.y, offset, accuracy: 1, "the page did not move")
        XCTAssertEqual(ben.frame.minY, anaTop, accuracy: 2, "Ben's card took Ana's place")
    }

    /// Two friends at AX5, Ana's card top `cardTopAboveTheScreen` points above the visible part; Ana's card goes, and
    /// Ben's card heads the screen.
    private func hideAnaAtAX5(cardTopAboveTheScreen: CGFloat) async throws {
        let (model, coordinator) = try openItemWithFriends(["ana", "ben"])
        let mounted = try mount(model: model, coordinator: coordinator, size: .accessibilityExtraExtraExtraLarge)
        defer { mounted.close() }
        let scroll = try await pageScrollView(mounted)
        let ana = try await mounted.waitForNode("Ana's card") { $0.identifier == provenanceID("ana") }
        let benBefore = try XCTUnwrap(windowNode(mounted, provenanceID("ben")))
        XCTAssertGreaterThan(benBefore.frame.minY - windowFrame(ana, in: mounted).minY, 700, "at AX5 a card is taller than the screen: the report's case")

        try await scrollContent(scroll, in: mounted, toTop: windowFrame(ana, in: mounted).minY - cardPadding + cardTopAboveTheScreen)
        try await hideSender(of: "ana", model: model, coordinator: coordinator)

        let ben = try await settledNode(mounted, scroll, "Ben's card") { $0.identifier == provenanceID("ben") }
        let shown = shownFrame(of: scroll, in: mounted.window)
        XCTAssertTrue(
            ben.frame.minY >= shown.minY - 1 && ben.frame.minY <= shown.minY + 120,
            "Ben's card heads the screen: its top at \(ben.frame.minY), the shown part \(shown.minY)...\(shown.maxY)"
        )
    }

    // MARK: - Fixtures

    /// "item-pill" with one friend's card per id, each from its own sender (the ids in `sameSender` share one) and named
    /// for it; the screen open on it.
    private func openItemWithFriends(_ ids: [String], sameSender: Set<String> = []) throws -> (Gate1AppModel, Build23SharingCoordinator) {
        let sharedSender = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        self.model = model
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        for id in ids {
            // 32 characters: a valid sender id.
            let sender = sameSender.contains(id) ? sharedSender : UUID().uuidString.replacingOccurrences(of: "-", with: "")
            let layer = ImportedCommentaryLayer(
                id: id, itemId: "item-pill", packageDigest: "digest-\(UUID().uuidString)", packageId: "package-\(id)",
                itemIdentity: SharedItemIdentity(itemType: .text, title: "Source"),
                displayLabel: id.capitalized, importedAt: Date(), sourceResolutionStatus: .resolved,
                isEnabled: true, isMuted: false, revealMode: .companion, senderId: sender)
            let margin = ImportedCommentaryInterjection(
                id: "\(id)-note", layerId: id, packageScopedId: "\(id)-note", createdAt: Date(),
                anchorEvidence: PortableAnchorEvidence(anchorType: .media),
                approvedTranscript: "\(id.capitalized)'s thought about this part, long enough to wrap onto a few lines.",
                audioPath: nil, audioDurationMs: 2_000,
                resolution: ImportedAnchorResolution(evidenceClass: .acousticVerified, localMediaTimeMs: 1_000, confidence: 1))
            _ = try store.importCommentaryLayer(layer, interjections: [margin])
            hiddenSenders.append(sender)
        }
        model.openItem(id: "item-pill")
        let coordinator = Build23SharingCoordinator(model: model)
        XCTAssertEqual(coordinator.importedLayers.map(\.id), ids, "every friend's card is on the item")
        return (model, coordinator)
    }

    /// "Hide this sender", confirmed: the card goes once the item is read again.
    private func hideSender(of layerID: String, alsoGone: [String] = [], model: Gate1AppModel,
                            coordinator: Build23SharingCoordinator) async throws {
        let gone = Set([layerID] + alsoGone)
        coordinator.send(.hideSender(layerID: layerID))
        await model.settleItemReload()
        try await pollUntil(timeout: .seconds(20)) { !coordinator.importedLayers.contains { gone.contains($0.id) } }
        XCTAssertFalse(coordinator.importedLayers.contains { gone.contains($0.id) }, "\(gone.sorted())'s cards went")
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

    /// The item page's scroll view: the tallest one that scrolls.
    private func pageScrollView(_ mounted: MountedTree) async throws -> UIScrollView {
        var found: UIScrollView?
        try await pollUntil(timeout: .seconds(20)) {
            mounted.window.layoutIfNeeded()
            var all: [UIScrollView] = []
            func walk(_ view: UIView) {
                if let scroll = view as? UIScrollView, scroll.isScrollEnabled, scroll.bounds.height > 200 { all.append(scroll) }
                view.subviews.forEach(walk)
            }
            walk(mounted.window)
            found = all.max { $0.bounds.height < $1.bounds.height }
            return found != nil
        }
        return try XCTUnwrap(found, "the item page's scroll view")
    }

    /// Scrolls so the point at `windowY` (read at the current offset) sits at the top of the shown part. The page must
    /// reach that far: an offset held at the end would test another case than the test's name.
    private func scrollContent(_ scroll: UIScrollView, in mounted: MountedTree, toTop windowY: CGFloat) async throws {
        let shown = shownFrame(of: scroll, in: mounted.window)
        let maxOffset = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        let target = scroll.contentOffset.y + windowY - shown.minY
        XCTAssertLessThanOrEqual(target, maxOffset + 1, "the page reaches the asked-for place")
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: min(target, maxOffset)), animated: false)
        try await settle(scroll)
        XCTAssertEqual(scroll.contentOffset.y, min(target, maxOffset), accuracy: 1, "the page stayed where it was scrolled")
    }

    /// Waits on the state: the offset and the content size the same on three reads in a row.
    private func settle(_ scroll: UIScrollView) async throws {
        var last = ""
        var sameReads = 0
        try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
            scroll.window?.layoutIfNeeded()
            let reading = "\(scroll.contentOffset.y) \(scroll.contentSize.height)"
            sameReads = reading == last ? sameReads + 1 : 0
            last = reading
            return sameReads >= 2
        }
    }

    /// The card's inset from its surface's edge to its heading (`ExperienceSurface`'s padding).
    private let cardPadding: CGFloat = 16

    /// Waits on the state: the page at rest, then the node's frame the same on three reads in a row, so a card still
    /// fading or moving up (#5818) is read where it ends.
    private func settledNode(_ mounted: MountedTree, _ scroll: UIScrollView, _ description: String,
                             _ matches: @escaping (AccessibilityNode) -> Bool) async throws -> AccessibilityNode {
        try await settle(scroll)
        var last: CGRect?
        var sameReads = 0
        var found: AccessibilityNode?
        try await pollUntil(timeout: .seconds(20), pollEvery: .milliseconds(50)) {
            found = windowNodes(mounted).first(where: matches)
            sameReads = found != nil && found?.frame == last ? sameReads + 1 : 0
            last = found?.frame
            return sameReads >= 2
        }
        return try XCTUnwrap(found, "\(description) is still on the page")
    }

    /// The part of the scroll view that shows content: its frame less the bars and the pinned start.
    private func shownFrame(of scroll: UIScrollView, in window: UIWindow) -> CGRect {
        scroll.convert(scroll.bounds.inset(by: scroll.adjustedContentInset), to: window)
    }

    private func windowFrame(_ node: AccessibilityNode, in mounted: MountedTree) -> CGRect {
        mounted.window.convert(node.frame, from: mounted.window.screen.coordinateSpace)
    }

    /// Nodes with their frames in the window's points (accessibility frames are in the screen's, #5514).
    private func windowNodes(_ mounted: MountedTree) -> [AccessibilityNode] {
        mounted.nodes().map { node in
            AccessibilityNode(label: node.label, identifier: node.identifier, traits: node.traits,
                              frame: windowFrame(node, in: mounted), inputLabels: node.inputLabels)
        }
    }

    private func windowNode(_ mounted: MountedTree, _ identifier: String) -> AccessibilityNode? {
        windowNodes(mounted).first { $0.identifier == identifier }
    }
}

private func provenanceID(_ layerID: String) -> String { "build23.imported.layer.\(layerID).provenance" }

/// A node's name for finding it again: its identifier, else its label.
private func key(_ node: AccessibilityNode) -> String? {
    if let id = node.identifier, !id.isEmpty { return "id \(id)" }
    if let label = node.label, !label.isEmpty { return "label \(label)" }
    return nil
}
