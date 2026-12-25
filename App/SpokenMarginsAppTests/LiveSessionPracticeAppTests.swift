import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #4678 Design, device conditions (burst): a double tap on Try It for 30 Seconds, or on Start Session, starts one session.
@MainActor
final class LiveSessionPracticeAppTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "live-practice-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testASecondStartWhileASessionExistsStartsNothing() throws {
        let screen = LiveSessionController(files: LiveSessionFileWorker(clock: { .distantPast }, root: root))
        screen.start(kind: .meeting, title: LiveSessionPractice.title, startPositionMs: nil, startWhere: nil)
        let first = try XCTUnwrap(screen.session)

        screen.start(kind: .meeting, title: LiveSessionPractice.title, startPositionMs: nil, startWhere: nil)
        XCTAssertEqual(screen.session?.id, first.id, "a second tap replaced the practice with another session")

        screen.discard()
        XCTAssertNil(screen.session)
        screen.start(kind: .meeting, title: "Standup", startPositionMs: nil, startWhere: nil)
        XCTAssertNotEqual(screen.session?.id, first.id, "after a discard, Start a Real Session starts a new one")
        XCTAssertEqual(screen.session?.title, "Standup")
        screen.discard()
    }
}

/// #6974: a start screen tile's sheet draws the kind its item carries. The device bug was the sheet's content running
/// against a copy of the screen that still held `.meeting`, so each test draws the sheet on a screen in that state.
@MainActor
final class LiveSessionTileSetupAppTests: XCTestCase {
    private var automation: Int32?

    override func setUp() async throws { automation = AccessibilityAutomation.enable() }
    override func tearDown() async throws { if let automation { AccessibilityAutomation.set(automation) } }

    func testTheLectureSheetShowsTitleTimeAndPageOnAScreenStillHoldingMeeting() async throws {
        let tree = try mountSheet(.other)
        defer { tree.close() }
        _ = try await tree.waitForNode("the sheet's heading") { $0.label == "New session" }
        _ = try await tree.waitForNode("Start Session") { $0.identifier == "liveSession.start" }
        let texts = texts(in: tree)
        XCTAssertTrue(texts.contains("Title"), "no Title field: \(texts)")
        XCTAssertTrue(texts.contains("Where are you now?"), "no time field: \(texts)")
        XCTAssertTrue(texts.contains { $0.hasPrefix("Page, chapter or percent") }, "no page field: \(texts)")
        XCTAssertFalse(texts.contains("Meeting name"), "the meeting's name field: \(texts)")
        XCTAssertFalse(tree.nodes().contains { $0.identifier == "liveSession.setup.joinedLate" }, "the meeting clock row")
    }

    func testTheMeetingSheetKeepsTheMeetingFields() async throws {
        let tree = try mountSheet(.meeting)
        defer { tree.close() }
        _ = try await tree.waitForNode("the sheet's heading") { $0.label == "New meeting" }
        _ = try await tree.waitForNode("the meeting clock row") { $0.identifier == "liveSession.setup.joinedLate" }
        let texts = texts(in: tree)
        XCTAssertTrue(texts.contains("Meeting name"), "no Meeting name field: \(texts)")
        XCTAssertFalse(texts.contains("Where are you now?"), "a time field on a meeting: \(texts)")
    }

    private func mountSheet(_ kind: ElsewhereKind) throws -> MountedTree {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        let screen = LiveSessionView(model: model) // never mounted itself, so its own kind is the initial `.meeting`
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 1200)
        window.rootViewController = UIHostingController(
            rootView: screen.startSheetView(.other(kind)).environmentObject(model))
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    /// Every label and every text field's placeholder on screen.
    private func texts(in tree: MountedTree) -> [String] {
        func placeholders(_ view: UIView) -> [String] {
            let own = (view as? UITextField).flatMap { $0.placeholder ?? $0.attributedPlaceholder?.string }
            return (own.map { [$0] } ?? []) + view.subviews.flatMap(placeholders)
        }
        return tree.nodes().compactMap(\.label) + placeholders(tree.window)
    }
}
