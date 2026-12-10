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
/// player the way a Library row does, and hears from the player's body, on every evaluation, whether it draws the split:
/// the first must, and none may draw the upright layout.
///
/// A first version read the accessibility tree at the first run-loop turn that showed the player, and passed without the
/// fix (branch-t3 on 2d14837): reading the tree lays the window out again, which delivers the measurement first.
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
        let probe = PlaybackSplitProbe()
        let root = try RootMount(model: model, splitProbe: probe)
        defer { root.close() }
        root.resize(to: CGSize(width: 667, height: 375)) // an iPhone SE on its side, as the Test Desk ran it
        root.settle(until: { model.screen == .home })
        model.openItemFromTap(id: item)
        root.settle(until: { model.screen == .item && model.selectedItem.id == item })
        XCTAssertEqual(model.screen, .item, "the item's page never opened")

        XCTAssertEqual(probe.drawsSplit, [], "the player was drawn before it was opened")
        _ = model.startItem(id: item)
        model.openPlayback()
        root.settle(until: { model.screen == .playback && probe.drawsSplit.contains(true) })
        let drawsSplit = probe.drawsSplit
        XCTAssertEqual(model.screen, .playback, "the player never opened")
        XCTAssertEqual(drawsSplit.first, true,
                       "the player opened on its side drew the upright layout in its first frame, then the split: \(drawsSplit)")
        XCTAssertFalse(drawsSplit.contains(false), "the player on its side drew the upright layout at some point: \(drawsSplit)")
    }
}
