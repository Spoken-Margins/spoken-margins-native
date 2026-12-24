@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #5357: the owner's long Substack post, on its third section of about ten, showed Skim either side of the chapter
/// title and nothing that reached the queue. The chapter row offers "Next in queue" only on an item's last stretch
/// (#3914). The dock now carries Next on every chapter while a queued item waits: since #6166 at the right end of the
/// transport, beside skip forward, and only while the chapter row isn't offering it. These mount the real playback
/// screen and read its accessibility tree.
@MainActor
final class PlaybackQueueNextTests: XCTestCase {
    private static let phones: [(name: String, size: CGSize)] = [
        ("iPhone 16 class", CGSize(width: 393, height: 852)),
        ("iPhone SE class", CGSize(width: 375, height: 667)),
    ]
    private static let queuedId = "queue-next-queued"
    /// The transport's row since #6166: speed, the skips, play, and Next.
    private static let rowIdentifiers = [
        "playback.rate.button", "playback.back.button", "playback.play.button", "playback.forward.button",
        PlaybackQueueNextButton.identifier,
    ]

    private var automationWasEnabled: Int32?

    override func setUp() async throws {
        automationWasEnabled = AccessibilityAutomation.enable()
    }

    override func tearDown() async throws {
        PlayQueueController.update(makeModel()) { $0.clear() }
        if let automationWasEnabled { AccessibilityAutomation.set(automationWasEnabled) }
    }

    // MARK: - The model

    /// Chapter 1 of 10 with an item queued: the chapter row's forward slot is Next chapter, so it can't reach the
    /// queue, and the dock's Next is offered.
    func testChapterOneOfTenWithAQueuedItemOffersNextInTheDock() {
        let model = makeArticleModel(queued: true)
        XCTAssertEqual(model.chapterRowQueuedNextId, Self.queuedId)
        XCTAssertEqual(model.chapterRowForwardControl, .nextChapterInSkimSlot, "the chapter row keeps Next chapter on chapter 1")
        XCTAssertEqual(model.queueSkipControl, .enabled)
    }

    func testNothingQueuedOffersNoNext() {
        XCTAssertEqual(makeArticleModel(queued: false).queueSkipControl, .hidden)
    }

    /// While a Skim summary plays, the chapter row's guard holds: no Next, so the two controls never disagree.
    func testASkimSummaryPlayingHidesNext() {
        let model = makeArticleModel(queued: true)
        model.snapshot.skimBridgeState = SkimBridgeState(
            direction: .forward, itemId: model.selectedItem.id, originMediaTimeMs: 0, summarySceneId: "c0",
            destinationSceneId: "c1", destinationMediaTimeMs: 1_000, summaryAssetId: "summary",
            wasSourcePlaying: false, status: .playing)
        XCTAssertEqual(model.queueSkipControl, .hidden)
    }

    // MARK: - The mounted screen

    /// Fails on the `main` before #5357: no control on chapter 1 reaches the queue.
    func testNextIsOnScreenOnChapterOneAtDefaultTextSize() async throws {
        for phone in Self.phones {
            let mounted = try mount(makeArticleModel(queued: true), size: phone.size, typeSize: .large)
            defer { mounted.close() }
            let next = try await mounted.waitForNode("Next in \(phone.name)") { $0.identifier == PlaybackQueueNextButton.identifier }
            XCTAssertEqual(next.label, "Next in queue")
            assertInside(next.frame, mounted.window, "\(phone.name): Next")
            XCTAssertGreaterThanOrEqual(next.frame.height, TapTarget.minimum - 0.5, "\(phone.name): Next is shorter than 44 pt")
            XCTAssertGreaterThanOrEqual(next.frame.width, TapTarget.minimum - 0.5, "\(phone.name): Next is narrower than 44 pt")
            let forward = try XCTUnwrap(mounted.nodes().first { $0.identifier == "playback.forward.button" })
            XCTAssertGreaterThanOrEqual(next.frame.minX, forward.frame.maxX - 0.5, "\(phone.name): Next is not right of skip forward")
            XCTAssertLessThan(abs(next.frame.midY - forward.frame.midY), 2, "\(phone.name): Next is not on the transport's line")
        }
    }

    /// Every control of the transport's row is in the window and none overlaps another, at the larger sizes too: the
    /// circles have fixed sizes and the flanks are 44 pt slots, so the row is 328 pt at every size (#6166).
    func testTheRowsControlsNeitherLeaveTheScreenNorOverlapAtLargeText() async throws {
        let sizes: [DynamicTypeSize] = [.xxxLarge, .accessibility3, .accessibility5]
        for phone in Self.phones {
            for size in sizes {
                let name = "\(phone.name) \(size)"
                let mounted = try mount(makeArticleModel(queued: true), size: phone.size, typeSize: size)
                defer { mounted.close() }
                let next = try await mounted.waitForNode("Next in \(name)") { $0.identifier == PlaybackQueueNextButton.identifier }
                let nodes = mounted.nodes()
                XCTAssertGreaterThanOrEqual(next.frame.width, TapTarget.minimum - 0.5, "\(name): Next is narrower than 44 pt")
                var frames: [(String, CGRect)] = []
                for identifier in Self.rowIdentifiers {
                    guard let node = nodes.first(where: { $0.identifier == identifier }) else {
                        XCTFail("\(name): \(identifier) is missing")
                        continue
                    }
                    // The dock scrolls at accessibility sizes, so there only the width is the window's to keep.
                    if size.isAccessibilitySize {
                        XCTAssertGreaterThanOrEqual(node.frame.minX, -0.5, "\(name): \(identifier) starts left of the window")
                        XCTAssertLessThanOrEqual(node.frame.maxX, mounted.window.bounds.maxX + 0.5,
                                                 "\(name): \(identifier) runs past the window's right edge")
                    } else {
                        assertInside(node.frame, mounted.window, "\(name): \(identifier)")
                    }
                    frames.append((identifier, node.frame))
                }
                for (index, first) in frames.enumerated() {
                    for second in frames.dropFirst(index + 1) {
                        let overlap = first.1.intersection(second.1)
                        XCTAssertTrue(overlap.isNull || overlap.width < 1 || overlap.height < 1,
                                      "\(name): \(first.0) \(first.1) overlaps \(second.0) \(second.1)")
                    }
                }
            }
        }
    }

    /// With an empty queue, the transport has no Next (its slot stays, empty, so play stays centred).
    func testAnEmptyQueueShowsNoNext() async throws {
        for phone in Self.phones {
            let mounted = try mount(makeArticleModel(queued: false), size: phone.size, typeSize: .large)
            defer { mounted.close() }
            _ = try await mounted.waitForNode("Speed in \(phone.name)") { $0.identifier == "playback.rate.button" }
            let nodes = mounted.nodes()
            XCTAssertFalse(nodes.contains { $0.identifier == PlaybackQueueNextButton.identifier }, "\(phone.name): Next with nothing queued")
        }
    }

    /// #5501: the old row under play couldn't shrink and ran about 2.7 pt off both edges of an iPhone SE at accessibility5.
    /// Since #6166 the speed flanks the transport, a row that can't shrink either: every size, both phones, nothing queued.
    func testTheRowWithNothingQueuedStaysInsideTheWindowAtLargeText() async throws {
        let identifiers = Self.rowIdentifiers.filter { $0 != PlaybackQueueNextButton.identifier }
        for phone in Self.phones {
            for size: DynamicTypeSize in [.xxxLarge, .accessibility3, .accessibility5] {
                let name = "\(phone.name) \(size), nothing queued"
                let mounted = try mount(makeArticleModel(queued: false), size: phone.size, typeSize: size)
                defer { mounted.close() }
                _ = try await mounted.waitForNode("Speed in \(name)") { $0.identifier == "playback.rate.button" }
                let nodes = mounted.nodes()
                for identifier in identifiers {
                    guard let node = nodes.first(where: { $0.identifier == identifier }) else {
                        XCTFail("\(name): \(identifier) is missing")
                        continue
                    }
                    XCTAssertGreaterThanOrEqual(node.frame.minX, -0.5, "\(name): \(identifier) starts left of the window")
                    XCTAssertLessThanOrEqual(node.frame.maxX, mounted.window.bounds.maxX + 0.5,
                                             "\(name): \(identifier) runs past the window's right edge")
                }
            }
        }
    }

    // MARK: - Helpers

    private func assertInside(_ frame: CGRect, _ window: UIWindow, _ what: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(window.bounds.insetBy(dx: -0.5, dy: -0.5).contains(frame),
                      "\(what) at \(frame) is not inside the window \(window.bounds)", file: file, line: line)
    }

    private func makeModel() -> Gate1AppModel {
        let database = FileManager.default.temporaryDirectory
            .appendingPathComponent("queue-next-\(UUID().uuidString).sqlite")
        // No bootstrap, playback or database reset: only the screen's published inputs.
        return Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: database)
    }

    /// A long article with ten chapters, playing in its first.
    private func makeArticleModel(queued: Bool) -> Gate1AppModel {
        let model = makeModel()
        let text = (1...200).map { "Sentence number \($0) of a long post that keeps going." }.joined(separator: " ")
        var article = ItemDetailState(id: "queue-next-article", title: "A long post", text: text)
        let step = text.count / 10
        article.chapters = (0..<10).map { index in
            Chapter(id: "c\(index)", title: "Section \(index + 1)", startChar: index * step,
                    endChar: index == 9 ? text.count : (index + 1) * step, percent: index * 10)
        }
        model.selectedItem = article.includingTimelineSource(nil)
        model.libraryItems = [
            LibraryItemRow(id: article.id, title: article.title, status: "Ready", canDelete: true),
            LibraryItemRow(id: Self.queuedId, title: "The queued one", status: "Ready", canDelete: true),
        ]
        var snapshot = SessionSnapshot()
        snapshot.itemId = model.selectedItem.id
        snapshot.targetType = TargetType.itemTextTTS.rawValue
        snapshot.status = .paused
        snapshot.currentTextStart = step / 2
        snapshot.chapterTitle = "Section 1"
        model.snapshot = snapshot
        PlayQueueController.update(model) { queue in
            queue.clear()
            if queued { queue.append(Self.queuedId) }
        }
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
