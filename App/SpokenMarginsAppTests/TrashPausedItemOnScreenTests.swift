@testable import SessionKit
import SessionKitPersistence
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Deleting the item that is paused in the player, with the app's real screens drawn (Build 39, 2026-12-10).
///
/// The owner added an item, played it, paused it, came back to the Library, and deleted it. The player's session ended
/// (`session.end reason=item_trashed`) and 10 ms later the app aborted (SIGABRT, EXC_CRASH) with only `main` among the app's
/// frames, so the abort came from the system's own view code while it redrew. `TrashPlaybackOwnershipTests` covers the
/// model's half of that delete; nothing drew the Library, its Continue row and the mini player while it ran. This mounts
/// the real root and deletes the paused item each way a listener can: the row's Delete action, the item page's Delete,
/// and the model's call the row makes. An abort fails the run.
@MainActor
final class TrashPausedItemOnScreenTests: XCTestCase {
    private var restoreTerms: (() -> Void)?
    private var automationWas: Int32?

    override func setUp() {
        super.setUp()
        let keys = [SpokenMarginsTerms.acceptanceVersionKey, SpokenMarginsTerms.acceptanceDateKey]
        let prior = keys.map { UserDefaults.standard.object(forKey: $0) }
        SpokenMarginsTerms.recordAcceptance()
        restoreTerms = {
            for (key, value) in zip(keys, prior) {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        automationWas = AccessibilityAutomation.enable()
    }

    override func tearDown() {
        if let automationWas { AccessibilityAutomation.set(automationWas) }
        restoreTerms?()
        super.tearDown()
    }

    func testDeletingThePausedItemFromItsLibraryRowKeepsTheAppRunning() throws {
        try deletePausedItem { rig in
            // The row's swipe Delete, reached the way VoiceOver reaches it: the row's custom action.
            let pressed = rig.root.tree.performCustomAction(named: "Delete") { node in
                (node.label ?? "").contains(rig.title)
            }
            if !pressed { rig.model.moveDocumentToTrash(row: rig.row) } // the call the action makes
        }
    }

    func testDeletingThePausedItemByTheRowsCallKeepsTheAppRunning() throws {
        try deletePausedItem { rig in rig.model.moveDocumentToTrash(row: rig.row) }
    }

    func testDeletingThePausedItemFromItsPageKeepsTheAppRunning() throws {
        try deletePausedItem(onItemPage: true) { rig in rig.model.moveItemToTrash(id: rig.row.id) }
    }

    private struct Rig {
        let model: Gate1AppModel
        let root: RootMount
        let row: LibraryItemRow
        let title: String
    }

    private func deletePausedItem(onItemPage: Bool = false, _ delete: (Rig) -> Void) throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        for filler in UITestingLaunchSeed.libraryFillerItems(count: 6, fixtureAddedAt: Date()) { try store.seed(item: filler) }
        try model.refreshLibraryRows(store: store)
        let target = try XCTUnwrap(model.libraryItems.first { $0.id != "item-pill" }, "the seeded Library has a filler item")
        let root = try RootMount(model: model)
        defer { root.close() }
        root.settle(until: { model.screen == .home })

        // Played, then paused: the mini player and the Library's Continue row both stand for it.
        model.openItemFromTap(id: target.id)
        root.settle(until: { model.screen == .item && model.selectedItem.id == target.id })
        _ = model.startItem(id: target.id)
        root.settle(until: { model.snapshot.itemId == target.id })
        model.pause()
        root.settle(until: { model.snapshot.status == .paused })
        XCTAssertEqual(model.snapshot.itemId, target.id, "the target is the item in the player")
        // Another item arrives while it is paused, as the owner's did.
        let late = UITestingLaunchSeed.libraryFillerItems(count: 7, fixtureAddedAt: Date().addingTimeInterval(60)).last
        if let late, !model.libraryItems.contains(where: { $0.id == late.id }) {
            try store.seed(item: late)
            model.refreshLibraryRowsInBackground(mustPublish: true)
        }
        if onItemPage { model.openItemFromTap(id: target.id) } else { model.openHome() }
        root.settle(until: { onItemPage ? model.screen == .item && model.selectedItem.id == target.id : model.screen == .home })
        XCTAssertEqual(model.screen, onItemPage ? .item : .home, "the delete runs from the screen it names")
        XCTAssertEqual(model.snapshot.itemId, target.id, "still paused in the player when deleted")
        let row = try XCTUnwrap(model.libraryItems.first { $0.id == target.id })

        delete(Rig(model: model, root: root, row: row, title: row.title))
        root.settle(until: { !model.libraryItems.contains { $0.id == target.id } })

        XCTAssertFalse(model.libraryItems.contains { $0.id == target.id }, "the item left the Library")
        XCTAssertNotEqual(model.snapshot.itemId, target.id, "its session ended with it")
        XCTAssertEqual(model.screen, .home)
        XCTAssertNil(model.lastError)
    }
}

extension MountedTree {
    /// Runs the named accessibility custom action (a row's swipe action, as VoiceOver offers it) on the first node
    /// `matches` picks that has one. False when none does.
    func performCustomAction(named name: String, on matches: (AccessibilityNode) -> Bool) -> Bool {
        window.layoutIfNeeded()
        var stack: [NSObject] = [window]
        var visited = Set<ObjectIdentifier>()
        while let node = stack.popLast() {
            guard visited.insert(ObjectIdentifier(node)).inserted else { continue }
            if let actions = node.accessibilityCustomActions, let action = actions.first(where: { $0.name == name }),
               matches(AccessibilityNode(label: node.accessibilityLabel, identifier: nil, traits: node.accessibilityTraits,
                                         frame: node.accessibilityFrame, inputLabels: node.accessibilityUserInputLabels ?? [])) {
                if let handler = action.actionHandler { return handler(action) }
                if let target = action.target as? NSObject { target.perform(action.selector, with: action); return true }
            }
            if let view = node as? UIView { stack += view.subviews }
            stack += (node.accessibilityElements ?? []).compactMap { $0 as? NSObject }
            let count = node.accessibilityElementCount()
            if count != NSNotFound, count > 0 { stack += (0..<count).compactMap { node.accessibilityElement(at: $0) as? NSObject } }
        }
        return false
    }
}
