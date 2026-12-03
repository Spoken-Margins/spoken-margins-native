import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #4050, the audit on 661554f: the "Where should this go?" sheet shows Your AI as one of its steps. A rules reply pasted
/// there (the paste row or Choose a File) opens Rules through `CollectionLinkRouter`, which switches the tab under the
/// sheet, and Your AI's row goes back to idle, so the sheet stayed up saying nothing while the rules waited out of
/// sight. The sheet now closes when the router opens Rules.
///
/// This mounts the real Settings presenter and the real sheet, then opens Rules the way `receiveAIRules` does. What it
/// does not cover: the paste itself (`AIRulesReplyTests`) and the Rules screen it lands on.
@MainActor
final class MarginDestinationSheetOpensRulesTests: XCTestCase {
    private var suites: [String] = []
    private var mountedWindow: UIWindow?

    override func tearDown() async throws {
        CollectionLinkRouter.shared.pending = nil
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        try await super.tearDown()
    }

    func testOpeningRulesClosesTheSheet() async throws {
        let (model, sheet) = makeModelAndSheet()
        let mounted = try mount(AnyView(Presenter(model: model, sheet: sheet)))
        defer { mounted.close() }

        sheet.open(model: model)
        try await waitUntil("the sheet presents") { self.mountedWindow?.rootViewController?.presentedViewController != nil }

        CollectionLinkRouter.shared.open(.rules, model: model)
        try await waitUntil("the sheet closes once Rules opens") {
            self.mountedWindow?.rootViewController?.presentedViewController == nil
        }
        XCTAssertFalse(sheet.isPresented)
    }

    // MARK: - Fixtures

    private struct Presenter: View {
        let model: Gate1AppModel
        @ObservedObject var sheet: MarginDestinationSettingsSheet

        var body: some View {
            NavigationStack { Text("Settings") }
                .marginDestinationSettingsSheet(sheet, model: model)
        }
    }

    private func makeModelAndSheet() -> (Gate1AppModel, MarginDestinationSettingsSheet) {
        let suite = "MarginDestinationSheetOpensRulesTests-\(UUID().uuidString)"
        suites.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set("notes", forKey: "marginDestinationV1")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        return (model, MarginDestinationSettingsSheet(defaults: defaults))
    }

    private func waitUntil(_ what: String, _ condition: @escaping @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTFail("Timed out waiting: \(what)")
    }

    // MARK: - Mounting

    @MainActor
    private struct Mounted {
        let window: UIWindow
        let previousKeyWindow: UIWindow?

        func close() {
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }
    }

    private func mount(_ view: AnyView) throws -> Mounted {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        let drawer = CatalogDrawerModel(store: nil, subscriptions: { [] }, follow: { _ in "" })
        window.rootViewController = UIHostingController(rootView: view.environmentObject(drawer))
        window.makeKeyAndVisible()
        mountedWindow = window
        return Mounted(window: window, previousKeyWindow: previousKeyWindow)
    }
}
