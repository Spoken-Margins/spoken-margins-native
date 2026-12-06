@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #5601: the owner saw two Share buttons on the Now tab at the end of an item ("End of the last scene", under a minute
/// left) and no Export, and asked for it at least three times. The player had three Shares (the row's, one beside Mark
/// complete and one under the Margin buttons once finished), all opening the same sheet, and Export only inside More.
/// These mount the real playback screen and count what is drawn. `scripts/tests/test_playback_one_share.py` guards the
/// same rule on every PR from the sources.
@MainActor
final class PlaybackWaysOutTests: XCTestCase {
    private static let phones: [(name: String, size: CGSize)] = [
        ("iPhone 16 class", CGSize(width: 393, height: 852)),
        ("iPhone SE class", CGSize(width: 375, height: 667)),
    ]
    private static let retiredShares = ["playback.share.button", "playback.finished.share.button"]

    private var automationWasEnabled: Int32?

    override func setUp() async throws {
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override func tearDown() async throws {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
    }

    /// Fails on the `main` before #5601: once finished, the screen drew the row's Share and a second labelled Share,
    /// and no Export at all.
    func testOneShareAndOneExportWhileListeningAndOnceFinished() async throws {
        for phase in [SessionPhase.itemPlayback, .finished] {
            for phone in Self.phones {
                for typeSize: DynamicTypeSize in [.large, .xxxLarge, .accessibility3] {
                    let name = "\(phone.name) \(typeSize) \(phase.rawValue)"
                    let mounted = try mount(makeModel(phase: phase, session: true), size: phone.size, typeSize: typeSize)
                    defer { mounted.close() }
                    let share = try await mounted.waitForNode("Share in \(name)") { $0.identifier == "playback.shareMargins.button" }
                    let nodes = mounted.nodes()
                    XCTAssertEqual(nodes.filter { $0.identifier == "playback.shareMargins.button" }.count, 1, "\(name): Share count")
                    XCTAssertEqual(nodes.filter { $0.identifier == "playback.export.button" }.count, 1, "\(name): Export count")
                    for retired in Self.retiredShares {
                        XCTAssertFalse(nodes.contains { $0.identifier == retired }, "\(name): \(retired) is back")
                    }
                    let export = try XCTUnwrap(nodes.first { $0.identifier == "playback.export.button" })
                    XCTAssertEqual(share.label, "Share Margins")
                    XCTAssertEqual(export.label, "Export")
                    XCTAssertFalse(export.traits.contains(.notEnabled), "\(name): Export is dimmed with a session")
                    for node in [share, export] {
                        XCTAssertGreaterThanOrEqual(node.frame.height, TapTarget.minimum - 0.5, "\(name): \(node.label ?? "") under 44 pt")
                        XCTAssertGreaterThanOrEqual(node.frame.minX, -0.5, "\(name): \(node.label ?? "") starts left of the window")
                        XCTAssertLessThanOrEqual(node.frame.maxX, mounted.window.bounds.maxX + 0.5,
                                                 "\(name): \(node.label ?? "") runs past the window's right edge")
                    }
                }
            }
        }
    }

    /// At the default size the row shows words, Export and Share among them, on both phone sizes.
    func testTheWordsRowIsShownAtTheDefaultSize() async throws {
        for phone in Self.phones {
            let mounted = try mount(makeModel(phase: .itemPlayback, session: true), size: phone.size, typeSize: .large)
            defer { mounted.close() }
            _ = try await mounted.waitForNode("Export in \(phone.name)") { $0.identifier == "playback.export.button" }
            XCTAssertTrue(mounted.nodes().contains { $0.identifier == "playback.secondaryRow.words" },
                          "\(phone.name): the words row did not fit at the default size")
        }
    }

    func testExportIsDimmedWithoutASession() async throws {
        let mounted = try mount(makeModel(phase: .itemPlayback, session: false), size: Self.phones[0].size, typeSize: .large)
        defer { mounted.close() }
        let export = try await mounted.waitForNode("Export") { $0.identifier == "playback.export.button" }
        XCTAssertTrue(export.traits.contains(.notEnabled))
    }

    /// Export opened from the player returns there; opened anywhere else, its leading button is Home, as before.
    func testExportFromThePlayerReturnsToThePlayer() {
        let model = makeModel(phase: .itemPlayback, session: true)
        model.screen = .playback
        model.openExport(returningToPlayback: true)
        XCTAssertEqual(model.screen, .export)
        XCTAssertTrue(model.exportReturnsToPlayback)
        model.returnFromExportToPlayback()
        XCTAssertEqual(model.screen, .playback)
        XCTAssertFalse(model.exportReturnsToPlayback)

        model.openExport()
        XCTAssertEqual(model.screen, .export)
        XCTAssertFalse(model.exportReturnsToPlayback, "Export opened elsewhere keeps Home")
    }

    /// If the session ended while Export was open, Back goes Home rather than doing nothing.
    func testBackWithNoSessionLeftGoesHome() {
        let model = makeModel(phase: .itemPlayback, session: true)
        model.openExport(returningToPlayback: true)
        model.snapshot.sessionId = nil
        model.returnFromExportToPlayback()
        XCTAssertEqual(model.screen, .home)
    }

    // MARK: - Helpers

    private func makeModel(phase: SessionPhase, session: Bool) -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory
            .appendingPathComponent("ways-out-\(UUID().uuidString).sqlite")
        // No bootstrap, playback or database reset: only the screen's published inputs.
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
        let text = (1...60).map { "Sentence number \($0) of a short post." }.joined(separator: " ")
        let article = ItemDetailState(id: "ways-out-article", title: "A short post", text: text)
        model.selectedItem = article.includingTimelineSource(nil)
        model.libraryItems = [LibraryItemRow(id: article.id, title: article.title, status: "Ready", canDelete: true)]
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.sessionId = session ? "ways-out-session" : nil
        snapshot.targetType = TargetType.itemTextTTS.rawValue
        snapshot.status = .paused
        snapshot.phase = phase
        snapshot.currentTextStart = text.count - 10
        model.snapshot = snapshot
        return model
    }

    private func mount(_ model: Gate1AppModel, size: CGSize, typeSize: DynamicTypeSize) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let host = UIHostingController(rootView: AnyView(
            PlaybackScreen().environmentObject(model).environment(\.dynamicTypeSize, typeSize)))
        host.safeAreaRegions = []
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }
}
