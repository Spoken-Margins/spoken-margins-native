@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #4688: the item screen's own header Share, pressed on the drawn screen. `ItemShareEntryTests` drives the model calls
/// behind it; these check the button is there with its name, and that the screen turns the answer into the alert or the
/// Share Margins review. The owner's report was a screen with no Share at all, which no model test can see.
@MainActor
final class ItemScreenShareButtonTests: XCTestCase {
    private var restoreTerms: (() -> Void)?
    private var automationWas: Int32?

    override func setUp() {
        super.setUp()
        restoreTerms = acceptTerms()
        automationWas = AccessibilityAutomation.enable()
    }

    override func tearDown() {
        if let automationWas { AccessibilityAutomation.set(automationWas) }
        restoreTerms?()
        super.tearDown()
    }

    func testTheHeaderShareSaysWhyWhenThereIsNothingToShare() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.openItem(id: "item-pill")
        let coordinator = Build23SharingCoordinator(model: model)
        let mounted = try mount(ItemScreenHost(model: model, coordinator: coordinator), size: .large)
        defer { mounted.close() }

        try await press(mounted, started: { alertController(in: mounted.window) != nil || model.isSharingInterjectionsPresented })

        let alert = try XCTUnwrap(alertController(in: mounted.window), "Share with no Margins opened a sheet, not the alert")
        XCTAssertEqual(alert.title, ItemShareStart.nothingYetTitle)
        XCTAssertEqual(alert.message, ItemShareStart.noMarginsMessage)
        XCTAssertEqual(alert.actions.compactMap(\.title), ["OK"], "one way out, and no dead-end action")
        XCTAssertFalse(model.isSharingInterjectionsPresented, "no empty Share Margins sheet behind the alert")

        alert.dismiss(animated: false)
        try await pollUntil(timeout: .seconds(20)) { alertController(in: mounted.window) == nil }
    }

    /// The report's case: Margins in the first listen and in the replay. At the default size and at AX5, the header's
    /// Share Margins opens the review holding both.
    func testTheHeaderShareOpensTheReviewWithEveryPassesMargins() async throws {
        for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let (model, passes) = try modelWithTwoPasses()
            let coordinator = Build23SharingCoordinator(model: model)
            let mounted = try mount(ItemScreenHost(model: model, coordinator: coordinator), size: size)
            defer { mounted.close() }

            let button = try await mounted.waitForNode("the header Share at \(size.rawValue)") { $0.identifier == "item.share.button" }
            XCTAssertEqual(button.label, "Share Margins", "Share is named for what it sends, apart from Export")
            // Share sits between back and the options menu; a crowded bar at AX5 must not push either out.
            _ = try await mounted.waitForNode("back at \(size.rawValue)") { $0.identifier == "item.home.button" }
            let options = "\(model.selectedItem.sourceNoun.capitalized) options"
            _ = try await mounted.waitForNode("\(options) at \(size.rawValue)") { $0.label == options }
            try await press(mounted, started: { model.isSharingInterjectionsPresented || alertController(in: mounted.window) != nil })

            XCTAssertNil(alertController(in: mounted.window), "\(size.rawValue): Share said there was nothing to share")
            _ = try await mounted.waitForNode("the review's Share at \(size.rawValue)") { $0.identifier == "build23.sender.review.share" }
            XCTAssertEqual(coordinator.snapshot.margins.count, 2, "\(size.rawValue): both passes' Margins are listed")
            XCTAssertEqual(Set(model.sharingState.drafts.map(\.interjection.sessionId)), Set(passes))
            // The outcome, not the hand-off: `entry` is a one-shot field the sheet's `.begin` reads and sets back to
            // `.chooseMargins` before it draws the review (#4647, "The entry applies once"), so by now it always reads
            // `.chooseMargins` (#5546). The friend sheet's stage is what the listener sees.
            XCTAssertEqual(coordinator.snapshot.stage, .review, "\(size.rawValue): the friend sheet on its review, not Export")
            XCTAssertEqual(model.sharingState.entry, .chooseMargins, "\(size.rawValue): the sheet took the review hand-off once")

            model.isSharingInterjectionsPresented = false
            try await pollUntil(timeout: .seconds(20)) { mounted.window.rootViewController?.presentedViewController == nil }
        }
    }

    /// #5755: the options menu carries one fixed id whatever the source is called, and VoiceOver still reads it by
    /// the source's own noun. The Test Desk had to find it by label, which changes with the noun.
    func testTheOptionsMenuHasOneIdAndANounLabelForEverySource() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let store = try XCTUnwrap(model.store)
        try store.saveItem(Item(id: "item-options-article", title: "An article", mediaType: "article", text: "Words to read.",
                                externalReference: "https://example.com/article", status: "ready"))
        try store.saveItem(Item(id: "item-options-episode", title: "An episode", mediaType: "podcast", text: nil,
                                externalReference: "https://example.com/episode.mp3", status: "ready"))
        try model.refreshLibraryRows(store: store)
        for (id, noun) in [("item-options-article", "Article"), ("item-options-episode", "Episode"), ("item-pill", "Text")] {
            model.openItem(id: id)
            XCTAssertEqual(model.selectedItem.sourceNoun.capitalized, noun, "\(id) is not read as the source the test names")
            let coordinator = Build23SharingCoordinator(model: model)
            let mounted = try mount(ItemScreenHost(model: model, coordinator: coordinator), size: .large)
            defer { mounted.close() }
            let menu = try await mounted.waitForNode("the options menu on \(id)") { $0.identifier == ItemOptionsMenu.identifier }
            XCTAssertEqual(ItemOptionsMenu.identifier, "item.options.menu", "the Test Desk's notes and J12 use this id")
            XCTAssertEqual(menu.label, "\(noun) options", "\(id): VoiceOver names the menu by the source's noun")
        }
    }

    // MARK: - Fixtures

    /// The Terms gate holds text playback on a fresh simulator, so accept them for the test and put them back.
    private func acceptTerms() -> () -> Void {
        let keys = [SpokenMarginsTerms.acceptanceVersionKey, SpokenMarginsTerms.acceptanceDateKey]
        let prior = keys.map { UserDefaults.standard.object(forKey: $0) }
        SpokenMarginsTerms.recordAcceptance()
        return {
            for (key, value) in zip(keys, prior) {
                if let value { UserDefaults.standard.set(value, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
    }

    /// A written Margin before Mark complete and "Start over", and one after, on "item-pill"; left on its screen.
    private func modelWithTwoPasses() throws -> (model: Gate1AppModel, passes: [String]) {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        model.startItem(id: "item-pill")
        model.beginWrittenMargin()
        model.saveWrittenMargin(text: "From the first listen")
        let first = try XCTUnwrap(model.snapshot.sessionId)
        model.markItemCompleted(id: "item-pill")
        model.startNewSession(id: "item-pill")
        let second = try XCTUnwrap(model.snapshot.sessionId)
        XCTAssertNotEqual(first, second)
        model.beginWrittenMargin()
        model.saveWrittenMargin(text: "From the replay")
        model.refreshMarginRows()
        model.openItem(id: "item-pill")
        return (model, [first, second])
    }

    private func mount(_ view: ItemScreenHost, size: UIContentSizeCategory) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.traitOverrides.preferredContentSizeCategory = size
        window.rootViewController = UIHostingController(rootView: view.environment(\.dynamicTypeSize, DynamicTypeSize(size) ?? .large))
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    /// Presses the header Share as VoiceOver does, or, when the bar button refuses the activation (hosted, it does), as
    /// a finger's tap ends: the control under its centre gets touchUpInside. Then waits for `started`.
    private func press(_ mounted: MountedTree, started: @escaping () -> Bool) async throws {
        let isShare: (AccessibilityNode) -> Bool = { $0.identifier == "item.share.button" }
        _ = try await mounted.waitForNode("the header Share", isShare)
        XCTAssertTrue(mounted.press(isShare), "no control under the header Share")
        try await pollUntil(timeout: .seconds(20)) { started() }
    }
}

/// The item screen in its navigation stack, presenting Share Margins as the app's root does.
private struct ItemScreenHost: View {
    @ObservedObject var model: Gate1AppModel
    let coordinator: Build23SharingCoordinator

    var body: some View {
        NavigationStack { ExperienceItemDetailScreen() }
            .environmentObject(model)
            .environmentObject(coordinator)
            .sheet(isPresented: $model.isSharingInterjectionsPresented) {
                Build23SenderSharingHost(coordinator: coordinator)
                    .environmentObject(model)
            }
    }
}

@MainActor
private func alertController(in window: UIWindow) -> UIAlertController? {
    var next = window.rootViewController
    while let controller = next {
        if let alert = controller as? UIAlertController { return alert }
        next = controller.presentedViewController
    }
    return nil
}
