@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #7148: at AX5 the item page of a cut article was wider than the screen, with its title, dates, length pill and
/// "Get the rest" cut off on both sides (Test Desk, PR #7151). This mounts the real screen at phone widths.
@MainActor
final class ItemPageFreeOpeningWidthTests: XCTestCase {
    private var automationWas: Int32?

    override func setUp() {
        super.setUp()
        automationWas = AccessibilityAutomation.enable()
    }

    override func tearDown() {
        if let automationWas { AccessibilityAutomation.set(automationWas) }
        super.tearDown()
    }

    func testAtAX5TheCutArticlesPageFitsTheScreen() async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        model.resetAndSeed()
        let title = "Sure Looks Like Insider Trading"
        let text = (0..<40).map { "Sentence \($0) says something more about the market." }.joined(separator: " ")
        XCTAssertNotNil(model.importBrowserTextItem(BrowserTextHandoff(
            captureMode: .readablePage,
            source: BrowserTextSource(url: "https://www.404media.co/sure-looks-like-insider-trading/", title: title),
            text: text, openingOnly: true)))
        XCTAssertEqual(model.selectedItem.openingOnly, true)
        let coordinator = Build23SharingCoordinator(model: model)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }

        // iPhone SE and iPhone 17.
        for width: CGFloat in [375, 402] {
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: width, height: scene.screen.bounds.height)
            window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
            window.rootViewController = UIHostingController(rootView: NavigationStack { ExperienceItemDetailScreen() }
                .environmentObject(model)
                .environmentObject(coordinator)
                .environment(\.dynamicTypeSize, .accessibility5))
            window.makeKeyAndVisible()
            let mounted = MountedTree(window: window, previousKeyWindow: previousKeyWindow)
            defer { mounted.close() }
            let button = try await mounted.waitForNode("Get the rest") { $0.identifier == "item.getTheRest.button" }
            let header = try await mounted.waitForNode("the title block") { $0.label?.contains(title) == true && $0.label?.contains("Added") == true }
            for (name, node) in [("Get the rest", button), ("the title, dates and pills", header)] {
                let frame = window.convert(node.frame, from: window.screen.coordinateSpace)
                XCTAssertGreaterThanOrEqual(frame.minX, -0.5, "\(name) starts on screen at \(width) pt: \(frame)")
                XCTAssertLessThanOrEqual(frame.maxX, width + 0.5, "\(name) ends on screen at \(width) pt: \(frame)")
            }
        }
    }
}
