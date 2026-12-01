import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #5610, seen on the owner's phone on Build 39 (71dedbf): Settings' "Where your Margins go" sheet closed and opened
/// itself again and again and took no taps. His Diagnostics said `screenRebuilds` MarginDestinationSheet:180x30, all
/// built again within a second of going: the sheet was presented from the row, inside Settings' Form, so each time the
/// Form re-hosted the row the sheet went with it and came back as a new screen. The same class as #4091.
///
/// Settings now presents it from its navigation stack, outside the Form, and the row only asks. These tests mount the
/// real row and the real presenter in a list whose row is given a new identity again and again, the strongest form of a
/// re-host (ordinary list churn does not re-host a row in a test harness; see `PresentationRebuildListRowTests`). With
/// the presenter outside the list the sheet is built once. The control puts the same presenter on the row, the shape
/// Build 39 had: it must be built again, or the churn no longer reaches the row and the first test proves nothing.
///
/// What this does not cover: that `SettingsScreen` applies the presenter outside its Form (read
/// `SettingsScreen.swift`, "Outside the Form"), and what the real Form does to re-host a row. The simulator run on the
/// issue covers both.
@MainActor
final class MarginDestinationSettingsSheetRehostTests: XCTestCase {
    private static let rowRebuilds = 8
    private var caught: [PresentationLedger.Rebuild] = []
    private var suites: [String] = []
    private var mountedWindow: UIWindow?

    override func setUp() async throws {
        try await super.setUp()
        caught = []
        PresentationTracker.shared.reset()
        // The control rebuilds the sheet on purpose, so these tests catch rebuilds instead of failing on them.
        PresentationTracker.shared.onRebuild = { [weak self] rebuild in
            Task { @MainActor in self?.caught.append(rebuild) }
        }
    }

    override func tearDown() async throws {
        PresentationRebuildGuard.shared?.attach()
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
        try await super.tearDown()
    }

    func testTheSettingsSheetIsBuiltOnceWhileTheFormRebuildsItsRow() async throws {
        let (model, sheet) = makeModelAndSheet(storedAnswer: "notes")
        let churn = Churn()
        let mounted = try mount(AnyView(ChurnedSettings(model: model, sheet: sheet, churn: churn, presenterOnRow: false)))
        defer { mounted.close() }

        sheet.open(model: model)
        try await waitForTheSheet()
        try await churnTheRow(churn)

        let ours = caught.filter { $0.place.hasPrefix("MarginDestinationSheet:") }
        XCTAssertTrue(ours.isEmpty, "The Settings sheet was built again \(ours.count) times while its row was rebuilt: "
                      + PresentationTracker.shared.summary)
        XCTAssertTrue(sheet.isPresented, "the sheet is still open after the row was rebuilt")
        XCTAssertNotNil(mountedWindow?.rootViewController?.presentedViewController, "the sheet is still on screen")
    }

    func testControlThePresenterOnTheRowIsBuiltAgainWithTheRow() async throws {
        let (model, sheet) = makeModelAndSheet(storedAnswer: "notes")
        let churn = Churn()
        let mounted = try mount(AnyView(ChurnedSettings(model: model, sheet: sheet, churn: churn, presenterOnRow: true)))
        defer { mounted.close() }

        sheet.open(model: model)
        try await waitForTheSheet()
        try await churnTheRow(churn)

        XCTAssertFalse(caught.filter { $0.place.hasPrefix("MarginDestinationSheet:") }.isEmpty,
                       "The sheet presented from the row was not built again when its row was rebuilt \(Self.rowRebuilds) "
                       + "times, so the churn no longer reaches the row: \(PresentationTracker.shared.summary)")
    }

    // MARK: - Fixtures

    @MainActor
    private final class Churn: ObservableObject {
        @Published var rowGeneration = 0
    }

    /// Settings' Import & Export section as the Form shows it, with the row rebuilt on each `rowGeneration`.
    private struct ChurnedSettings: View {
        let model: Gate1AppModel
        @ObservedObject var sheet: MarginDestinationSettingsSheet
        @ObservedObject var churn: Churn
        let presenterOnRow: Bool

        var body: some View {
            if presenterOnRow {
                form(row: MarginDestinationSettingsRow(model: model, sheet: sheet)
                    .marginDestinationSettingsSheet(sheet, model: model))
            } else {
                form(row: MarginDestinationSettingsRow(model: model, sheet: sheet))
                    .marginDestinationSettingsSheet(sheet, model: model)
            }
        }

        private func form(row: some View) -> some View {
            NavigationStack {
                Form {
                    Section("Import & Export") {
                        row.id(churn.rowGeneration)
                        ForEach(0..<12, id: \.self) { Text("Row \($0)") }
                    }
                }
            }
        }
    }

    private func makeModelAndSheet(storedAnswer: String) -> (Gate1AppModel, MarginDestinationSettingsSheet) {
        let suite = "MarginDestinationSettingsSheetRehostTests-\(UUID().uuidString)"
        suites.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(storedAnswer, forKey: "marginDestinationV1")
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        return (model, MarginDestinationSettingsSheet(defaults: defaults))
    }

    private func churnTheRow(_ churn: Churn) async throws {
        // fixed-count ok: it makes `rowRebuilds` row rebuilds, one per pass, and waits for nothing
        for _ in 0..<Self.rowRebuilds {
            churn.rowGeneration += 1
            try await Task.sleep(for: .milliseconds(700))
        }
        try await Task.sleep(for: .milliseconds(500))
    }

    private func waitForTheSheet() async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if mountedWindow?.rootViewController?.presentedViewController != nil { return }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTFail("The sheet never presented")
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
