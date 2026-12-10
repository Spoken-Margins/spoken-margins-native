import SessionKit
import SwiftUI
import XCTest
@testable import SpokenMarginsApp

/// Opening the player with the phone already on its side draws the split in the player's first frame (#6098).
///
/// The Test Desk saw the upright layout for about 130 ms, then a cross-fade into the split, when "Chemical Weapons
/// Convention" was started from the Library on an iPhone SE held on its side (T4 on PR #6092 at 6fd2349). The player
/// learned its window only from its own `onGeometryChange`, whose action runs after the first frame, so that frame had no
/// split and the change animated. This mounts the app's real root, `Gate1RootView`, in a landscape window, opens the
/// player the way a Library row does, and turns the run loop one short step at a time: the first turn that draws the
/// player's pane switch must also draw the split's column.
@MainActor
final class PlaybackOpensOnItsSideTests: XCTestCase {
    private var automationWasEnabled: Int32?
    private var restoreTerms: (() -> Void)?

    override func setUp() {
        super.setUp()
        automationWasEnabled = AccessibilityAutomation.enable()
        let keys = [SpokenMarginsTerms.acceptanceVersionKey, SpokenMarginsTerms.acceptanceDateKey]
        let prior = keys.map { UserDefaults.standard.object(forKey: $0) }
        SpokenMarginsTerms.recordAcceptance()
        restoreTerms = {
            for (key, value) in zip(keys, prior) {
                if let value { UserDefaults.standard.set(value, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
    }

    override func tearDown() {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
        restoreTerms?()
        super.tearDown()
    }

    func testThePlayerOpenedOnItsSideDrawsTheSplitInItsFirstFrame() throws {
        // Only a phone splits (`PlayerSplitLayout.decide`); an iPad keeps the stacked layout on its side.
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "the landscape split is for phones only")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let item = "item-pill"
        let root = try RootMount(model: model)
        defer { root.close() }
        root.resize(to: CGSize(width: 667, height: 375)) // an iPhone SE on its side, as the Test Desk ran it
        root.settle(until: { model.screen == .home })
        model.openItemFromTap(id: item)
        root.settle(until: { model.screen == .item && model.selectedItem.id == item })
        XCTAssertEqual(model.screen, .item, "the item's page never opened")

        _ = model.startItem(id: item)
        model.openPlayback()
        // The deadline is only a ceiling: the loop ends at the first turn that draws the player.
        var firstDrawn: [AccessibilityNode]?
        let deadline = Date().addingTimeInterval(15)
        while firstDrawn == nil, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.001))
            let nodes = root.tree.nodes()
            if nodes.contains(where: { $0.identifier == "playback.now.button" }) { firstDrawn = nodes }
        }
        let nodes = try XCTUnwrap(firstDrawn, "the player's pane switch was never drawn")
        XCTAssertTrue(nodes.contains { $0.identifier == "playback.splitColumn" },
                      "the first frame of the player opened on its side has no split column: it drew the upright layout first")

        // Settled, it is still split: the first frame was not a different layout that the measurement then replaced.
        root.settle(until: { root.tree.nodes().contains { $0.identifier == "playback.splitColumn" } })
        XCTAssertTrue(root.tree.nodes().contains { $0.identifier == "playback.splitColumn" },
                      "the player on its side never settled into the split")
    }
}
