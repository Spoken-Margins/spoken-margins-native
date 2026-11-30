@testable import SessionKit
@testable import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#5519): draws every place **Share collection** shows (a Following chip's menu actions, a
/// collection's Following screen and the share sheet that follows) for a collection "HIST 210" that holds one followed
/// show and has a Library part. Each picture is printed into the test log as base64 lines `SMSHOT <name> <i>/<n> <data>`,
/// with `SMNODE` lines for the labels and `SMACTION` lines for a chip's actions.
@MainActor
final class ShareCollectionLookTests: XCTestCase {
    override func tearDown() async throws {
        FollowListsState.shared.publish([])
        try await super.tearDown()
    }

    func testFollowListScreenShareRow() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let (model, subscription) = try await makeModel()
        let mounted = try mount(AnyView(NavigationStack {
            FollowListScreen(model: model, subscriptions: [subscription], artwork: FollowingArtworkCache(), listID: "look-list")
        }))
        defer { mounted.close() }
        _ = try await mounted.waitForNode("the collection screen") { $0.label == "History Hour" || $0.identifier == "followList.include" }
        try await Task.sleep(for: .milliseconds(1500))
        dump("followlist-top", mounted)
        for step in 1...3 {
            scrollDown(mounted.window)
            try await Task.sleep(for: .milliseconds(800))
            dump("followlist-scrolled-\(step)", mounted)
        }
    }

    func testChipMenuActions() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let (model, _) = try await makeModel()
        let drawer = CatalogDrawerModel(store: nil, subscriptions: { [] }, follow: { _ in "" })
        let mounted = try mount(AnyView(NavigationStack { ExperienceSourcesScreen(model: model) }
            .environmentObject(model).environmentObject(drawer)))
        defer { mounted.close() }
        let chipID = "sources.list.chip.look-list"
        _ = try await mounted.waitForNode("the HIST 210 chip") { $0.identifier == chipID }
        try await Task.sleep(for: .milliseconds(1500))
        var visited = Set<ObjectIdentifier>()
        if let chip = Self.element(in: mounted.window, identifier: chipID, visited: &visited) {
            print("SMACTION chip label=\"\(chip.accessibilityLabel ?? "")\" actions=\((chip.accessibilityCustomActions ?? []).map(\.name))")
        } else {
            print("SMACTION chip not found")
        }
        dump("following-chips", mounted)
    }

    func testShareSheet() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let (model, subscription) = try await makeModel()
        let list = try XCTUnwrap(FollowListsState.shared.lists.first { $0.id == "look-list" })
        let mounted = try mount(AnyView(Color.clear.sheet(isPresented: .constant(true)) {
            ShareFollowListSheet(model: model, list: list, subscriptions: [subscription])
        }))
        defer { mounted.close() }
        try await Task.sleep(for: .milliseconds(4000))
        dump("share-sheet", mounted)
        if let presented = mounted.window.rootViewController?.presentedViewController {
            print("SMNODE share-sheet presented=\(type(of: presented)) child=\(presented.presentedViewController.map { "\(type(of: $0))" } ?? "-")")
        }
    }

    // MARK: - Seeding

    private func makeModel() async throws -> (Gate1AppModel, FeedSubscription) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        model.declineCurrentTerms()
        let store = try XCTUnwrap(model.store)
        let when = Date(timeIntervalSince1970: 1_790_000_000)
        let subscription = FeedSubscription(
            id: "look-sub",
            source: SourceIdentity(id: "look-source", kind: .podcastFeed, canonicalURL: "https://example.com/history.xml",
                                   host: "example.com", title: "History Hour"),
            createdAt: when)
        try store.saveFeedSubscription(subscription)
        model.feedSubscriptions = [subscription]
        try store.saveFollowList(FollowList(id: "look-list", name: "HIST 210", createdAt: when,
                                            members: [FollowListEditing.member(for: subscription)]))
        try store.saveItemCollection(ItemCollection(id: "look-collection", name: "HIST 210", createdAt: when))
        try model.refreshLibraryRows(store: store)
        await model.reloadFollowLists()
        print("SMNODE seed lists=\(FollowListsState.shared.lists.map(\.name)) collections=\(model.libraryCollections.collections.map(\.name)) shareList=\"\(ListLinkWords.shareList)\" footer=\"\(ListLinkWords.shareListFooter)\"")
        return (model, subscription)
    }

    // MARK: - Looking

    private func dump(_ name: String, _ mounted: MountedTree) {
        mounted.window.layoutIfNeeded()
        for node in mounted.nodes() where !(node.label ?? "").isEmpty {
            print("SMNODE \(name) \(node.identifier ?? "-") \"\(node.label ?? "")\" \(node.frame)")
        }
        shot(name, mounted.window)
    }

    private func scrollDown(_ window: UIWindow) {
        guard let scroll = Self.scrollViews(in: window).max(by: { $0.contentSize.height < $1.contentSize.height }) else { return }
        let maxY = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
        let next = min(maxY, scroll.contentOffset.y + scroll.bounds.height * 0.7)
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: next), animated: false)
    }

    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        var found: [UIScrollView] = []
        if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height { found.append(scroll) }
        for child in view.subviews { found += scrollViews(in: child) }
        return found
    }

    private static func element(in node: NSObject, identifier: String, visited: inout Set<ObjectIdentifier>) -> NSObject? {
        guard visited.insert(ObjectIdentifier(node)).inserted else { return nil }
        let selector = NSSelectorFromString("accessibilityIdentifier")
        if node.responds(to: selector), node.perform(selector)?.takeUnretainedValue() as? String == identifier { return node }
        var children: [NSObject] = []
        if let view = node as? UIView { children += view.subviews }
        children += (node.accessibilityElements ?? []).compactMap { $0 as? NSObject }
        let count = node.accessibilityElementCount()
        if count != NSNotFound, count > 0 { children += (0..<count).compactMap { node.accessibilityElement(at: $0) as? NSObject } }
        for child in children {
            if let found = element(in: child, identifier: identifier, visited: &visited) { return found }
        }
        return nil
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
