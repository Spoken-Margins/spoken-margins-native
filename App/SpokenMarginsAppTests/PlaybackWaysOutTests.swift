@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #5601: the owner saw two Share buttons on the Now tab at the end of an item ("End of the last scene", under a minute
/// left) and no Export, and asked for it at least three times. #6166 (2026-12-11): he found the row under play crowded
/// and Now's top right empty, so Share and ⋯ moved to the top right, the row went, and Export and Share come into the
/// dock with Mark complete. These mount the real playback screen and count what is drawn.
/// `scripts/tests/test_playback_one_share.py` guards the same rule on every PR from the sources.
@MainActor
final class PlaybackWaysOutTests: XCTestCase {
    private static let phones: [(name: String, size: CGSize)] = [
        ("iPhone 16 class", CGSize(width: 393, height: 852)),
        ("iPhone SE class", CGSize(width: 375, height: 667)),
    ]
    private static let retiredShares = ["playback.share.button", "playback.finished.share.button"]
    private static let retiredRow = ["playback.home.button", "playback.options.button"]
    private static let endShare = PlaybackScreen.endLineShareIdentifier
    private static let queuedId = "ways-out-queued"

    private var automationWasEnabled: Int32?

    override func setUp() async throws {
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override func tearDown() async throws {
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
    }

    /// Near the end, and once finished: the top right's Share, and one end line with Export and its Share. Fails on the
    /// `main` before #6166, whose row drew one Share and no end line.
    func testAtTheEndTheEndLineDrawsExportAndShareBesideTheTopRightShare() async throws {
        for phase in [SessionPhase.itemPlayback, .finished] {
            for phone in Self.phones {
                for typeSize: DynamicTypeSize in [.large, .xxxLarge, .accessibility3, .accessibility5] {
                    let name = "\(phone.name) \(typeSize) \(phase.rawValue)"
                    let mounted = try mount(makeModel(phase: phase, session: true), size: phone.size, typeSize: typeSize)
                    defer { mounted.close() }
                    let end = try await mounted.waitForNode("End Share in \(name)") { $0.identifier == Self.endShare }
                    let nodes = mounted.nodes()
                    // Places, not nodes: a toolbar button can be vended twice (its bar host and its SwiftUI element) at
                    // one frame, which branch-t3 on db9800e counted as two Shares. A second Share is a second place.
                    XCTAssertEqual(Self.places(nodes, "playback.shareMargins.button"), 1, "\(name): top right Share at "
                                   + "\(nodes.filter { $0.identifier == "playback.shareMargins.button" }.map(\.frame))")
                    XCTAssertEqual(Self.places(nodes, Self.endShare), 1, "\(name): end Share")
                    XCTAssertEqual(nodes.filter { $0.identifier == "playback.export.button" }.count, 1, "\(name): Export count")
                    XCTAssertEqual(nodes.filter { $0.identifier == "playback.markComplete.button" }.count,
                                   phase == .finished ? 0 : 1, "\(name): Mark complete")
                    for retired in Self.retiredShares + Self.retiredRow {
                        XCTAssertFalse(nodes.contains { $0.identifier == retired }, "\(name): \(retired) is back")
                    }
                    let export = try XCTUnwrap(nodes.first { $0.identifier == "playback.export.button" })
                    XCTAssertEqual(end.label, "Share Margins")
                    XCTAssertEqual(export.label, "Export")
                    XCTAssertFalse(export.traits.contains(.notEnabled), "\(name): Export is dimmed with a session")
                    XCTAssertLessThan(abs(export.frame.midY - end.frame.midY), 2, "\(name): Export and Share are not one line")
                    for node in [end, export] {
                        XCTAssertGreaterThanOrEqual(node.frame.height, TapTarget.minimum - 0.5, "\(name): \(node.label ?? "") under 44 pt")
                        XCTAssertGreaterThanOrEqual(node.frame.minX, -0.5, "\(name): \(node.label ?? "") starts left of the window")
                        XCTAssertLessThanOrEqual(node.frame.maxX, mounted.window.bounds.maxX + 0.5,
                                                 "\(name): \(node.label ?? "") runs past the window's right edge")
                    }
                }
            }
        }
    }

    /// Test Desk on 5917961: on an iPhone SE at accessibility3 to 5 the end line cut "Mark complete" to "Mark comp…" in
    /// 212 pt. VoiceOver reads the whole label either way, so only the frame can see the cut: the button must be as wide
    /// as its words on one line, or tall enough to hold them on two.
    ///
    /// The words are measured at the size the line draws them, not a fixed one (#6671). Since #6646 (#5970) the line stops
    /// growing at the largest of accessibility1, 2 and 3 where the words fit one line beside the icons; this test still
    /// measured them at accessibility3 (286 pt on an iPhone 16) against a button drawn whole at accessibility1 (203 pt),
    /// and main-t3 went red on ad3a3ea with nothing cut. The drawn size comes from the screen's own rule for the dock's
    /// width (upright: the window, at most 620 pt, less the dock's 22 pt sides); the frame is SwiftUI's, so a rule that
    /// picked a size too large for the room still fails here.
    func testMarkCompleteReadsWholeOnTheEndLineAtLargeText() async throws {
        for phone in Self.phones {
            for typeSize: DynamicTypeSize in [.accessibility3, .accessibility4, .accessibility5] {
                let name = "\(phone.name) \(typeSize)"
                let mounted = try mount(makeModel(phase: .itemPlayback, session: true), size: phone.size, typeSize: typeSize)
                defer { mounted.close() }
                let mark = try await mounted.waitForNode("Mark complete in \(name)") { $0.identifier == "playback.markComplete.button" }
                let drawn = PlaybackEndLineTextSize.cap(rowWidth: Double(min(phone.size.width, 620) - 44)).size
                let oneLine = UIHostingController(rootView: Label("Mark complete", systemImage: "checkmark.circle")
                    .minimumTapTarget()
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                    .fixedSize()
                    .environment(\.dynamicTypeSize, drawn))
                    .sizeThatFits(in: CGSize(width: 2_000, height: 2_000))
                print("PlaybackWaysOut Mark complete \(name): frame \(mark.frame.size), one line at \(drawn) needs \(oneLine)")
                let fitsOnOneLine = mark.frame.width + 0.5 >= oneLine.width * 0.8 // the line's 0.8 scale floor
                let wraps = mark.frame.height >= oneLine.height * 1.4
                XCTAssertTrue(fitsOnOneLine || wraps,
                              "\(name): Mark complete is \(mark.frame.size), its words need \(oneLine) on one line, so they are cut")
                XCTAssertLessThanOrEqual(mark.frame.maxX, mounted.window.bounds.maxX + 0.5, "\(name): Mark complete runs off the window")
            }
        }
    }

    /// Mid-item, Now draws Share only at the top right, Export only in the ⋯, and nothing under the transport.
    func testMidItemShareIsAtTheTopRightAndNothingSitsUnderTheTransport() async throws {
        for phone in Self.phones {
            for typeSize: DynamicTypeSize in [.large, .accessibility5] {
                let name = "\(phone.name) \(typeSize)"
                let model = makeModel(phase: .itemPlayback, session: true)
                model.snapshot.currentTextStart = 10
                let mounted = try mount(model, size: phone.size, typeSize: typeSize)
                defer { mounted.close() }
                let share = try await mounted.waitForNode("Share in \(name)") { $0.identifier == "playback.shareMargins.button" }
                let nodes = mounted.nodes()
                XCTAssertTrue(nodes.contains { $0.identifier == "playback.paneMenu.button" }, "\(name): the ⋯ is missing")
                for gone in [Self.endShare, "playback.export.button", "playback.markComplete.button"] + Self.retiredRow {
                    XCTAssertFalse(nodes.contains { $0.identifier == gone }, "\(name): \(gone) is drawn mid-item")
                }
                let play = try XCTUnwrap(nodes.first { $0.identifier == "playback.play.button" })
                XCTAssertLessThan(share.frame.maxY, play.frame.minY, "\(name): Share is not above the transport")
            }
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

    /// Audit of bd8cae2: Export from the player, then its Share, then the sheet's Export, must still say Back. The
    /// sheet's Export reopens Export (`openExportFromShareSheet`) before the screen's own close handler runs.
    func testTheShareSheetsExportKeepsBackToThePlayer() {
        let model = makeModel(phase: .itemPlayback, session: true)
        model.openExport(returningToPlayback: true)
        model.openExportFromShareSheet(sessionId: "ways-out-session")
        XCTAssertEqual(model.screen, .export)
        XCTAssertTrue(model.exportReturnsToPlayback, "Back to the player was lost across Export -> Share -> Export")

        model.openHome()
        model.openExportFromShareSheet(sessionId: "ways-out-session")
        XCTAssertFalse(model.exportReturnsToPlayback, "A share sheet opened elsewhere keeps Export's Home")
    }

    /// Audit of bd8cae2: with an item queued, five icons, the speed and Next ran off a 375 pt phone above the default
    /// text size. Since #6166: the transport with its flanks, and the end line, stay inside the window and none overlaps.
    func testWithAQueuedItemTheRowStaysInsideASmallPhone() async throws {
        for typeSize in [DynamicTypeSize.large, .xLarge, .xxxLarge, .accessibility3, .accessibility5] {
            let phone = Self.phones[1]
            let name = "\(phone.name) \(typeSize), queued"
            let model = makeModel(phase: .itemPlayback, session: true)
            model.libraryItems.append(LibraryItemRow(id: Self.queuedId, title: "The queued one", status: "Ready", canDelete: true))
            PlayQueueController.update(model) { queue in
                queue.clear()
                queue.append(Self.queuedId)
            }
            defer { PlayQueueController.update(model) { $0.clear() } }
            let mounted = try mount(model, size: phone.size, typeSize: typeSize)
            defer { mounted.close() }
            // At the end of the item the chapter row offers Next in queue, so the transport's own Next may be left out.
            _ = try await mounted.waitForNode("End Share in \(name)") { $0.identifier == Self.endShare }
            let nodes = mounted.nodes()
            var frames: [(String, CGRect)] = []
            let next = nodes.contains { $0.identifier == PlaybackQueueNextButton.identifier }
                ? [PlaybackQueueNextButton.identifier] : ["playback.nextInQueue.button"]
            for identifier in ["playback.rate.button", "playback.back.button", "playback.play.button", "playback.forward.button",
                               "playback.markComplete.button", "playback.export.button", Self.endShare] + next {
                guard let node = nodes.first(where: { $0.identifier == identifier }) else {
                    XCTFail("\(name): \(identifier) is missing")
                    continue
                }
                XCTAssertGreaterThanOrEqual(node.frame.minX, -0.5, "\(name): \(identifier) starts left of the window")
                XCTAssertLessThanOrEqual(node.frame.maxX, mounted.window.bounds.maxX + 0.5, "\(name): \(identifier) runs off the right edge")
                frames.append((identifier, node.frame))
            }
            for (index, first) in frames.enumerated() {
                for second in frames.dropFirst(index + 1) {
                    let overlap = first.1.intersection(second.1)
                    XCTAssertTrue(overlap.isNull || overlap.width < 1 || overlap.height < 1,
                                  "\(name): \(first.0) overlaps \(second.0)")
                }
            }
        }
    }

    // MARK: - Helpers

    /// How many distinct places on screen draw a node with this identifier, to the point.
    private static func places(_ nodes: [AccessibilityNode], _ identifier: String) -> Int {
        Set(nodes.filter { $0.identifier == identifier }.map { node in
            let f = node.frame
            return [f.minX, f.minY, f.width, f.height].map { Int($0.rounded()) }
        }).count
    }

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
