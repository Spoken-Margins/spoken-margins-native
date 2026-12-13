@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #5357: the owner's long Substack post, on its third section of about ten, showed Skim either side of the chapter
/// title and nothing that reached the queue. The chapter row offers "Next in queue" only on an item's last stretch
/// (#3914). The dock's bottom row now carries Next on every chapter while a queued item waits. These mount the real
/// playback screen and read its accessibility tree.
@MainActor
final class PlaybackQueueNextTests: XCTestCase {
    private static let phones: [(name: String, size: CGSize)] = [
        ("iPhone 16 class", CGSize(width: 393, height: 852)),
        ("iPhone SE class", CGSize(width: 375, height: 667)),
    ]
    private static let queuedId = "queue-next-queued"
    private static let rowIdentifiers = [
        "playback.home.button", "playback.rate.button", "playback.export.button", "playback.shareMargins.button",
        "playback.options.button",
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
            let layout = mounted.nodes().first { $0.identifier?.hasPrefix("playback.secondaryRow.") == true }?.identifier
            print("PlaybackQueueNext \(phone.name) .large: \(layout ?? "no layout identifier found")")
        }
    }

    /// Every control of the row is in the window and none overlaps another, at the larger sizes too. At accessibility
    /// sizes Next is a line of its own.
    func testTheRowsControlsNeitherLeaveTheScreenNorOverlapAtLargeText() async throws {
        let sizes: [DynamicTypeSize] = [.xxxLarge, .accessibility3, .accessibility5]
        for phone in Self.phones {
            for size in sizes {
                let name = "\(phone.name) \(size)"
                let mounted = try mount(makeArticleModel(queued: true), size: phone.size, typeSize: size)
                defer { mounted.close() }
                let next = try await mounted.waitForNode("Next in \(name)") { $0.identifier == PlaybackQueueNextButton.identifier }
                let nodes = mounted.nodes()
                if size.isAccessibilitySize {
                    // The full-width line of its own (layout C), read from the button rather than its container.
                    XCTAssertGreaterThan(next.frame.width, mounted.window.bounds.width / 2, "\(name): Next is not a line of its own")
                    XCTAssertGreaterThanOrEqual(next.frame.height, 52 - 0.5, "\(name): Next is shorter than 52 pt")
                }
                let layout = nodes.first { $0.identifier?.hasPrefix("playback.secondaryRow.") == true }?.identifier
                print("PlaybackQueueNext \(name): \(layout ?? "no layout identifier found")")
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

    /// With an empty queue, the row has no Next. (Since #5601 it uses the words, icons and two-line layouts with or
    /// without a queue, so a layout identifier is no longer a sign of Next.)
    func testAnEmptyQueueShowsNoNext() async throws {
        for phone in Self.phones {
            let mounted = try mount(makeArticleModel(queued: false), size: phone.size, typeSize: .large)
            defer { mounted.close() }
            _ = try await mounted.waitForNode("Library in \(phone.name)") { $0.identifier == "playback.home.button" }
            let nodes = mounted.nodes()
            XCTAssertFalse(nodes.contains { $0.identifier == PlaybackQueueNextButton.identifier }, "\(phone.name): Next with nothing queued")
        }
    }

    /// #5501: Library, the speed, Share and More are one row (Export joined it in #5601) that can't shrink. At accessibility5 it ran about 2.7 pt off
    /// both edges of an iPhone SE, with or without a queue (only the queued case was measured). Every size, both phones,
    /// nothing queued.
    func testTheRowWithNothingQueuedStaysInsideTheWindowAtLargeText() async throws {
        let identifiers = Self.rowIdentifiers.filter { $0 != PlaybackQueueNextButton.identifier }
        for phone in Self.phones {
            for size: DynamicTypeSize in [.xxxLarge, .accessibility3, .accessibility5] {
                let name = "\(phone.name) \(size), nothing queued"
                let mounted = try mount(makeArticleModel(queued: false), size: phone.size, typeSize: size)
                defer { mounted.close() }
                _ = try await mounted.waitForNode("Library in \(name)") { $0.identifier == "playback.home.button" }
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

    /// #5753: at accessibility5 on an iPhone SE the Next line was 331 pt wide and its words were cut to "Next in q…".
    /// The accessibility label reads "Next in queue" even when the drawn text is cut, so only a width can see it: the
    /// button's frame on the real screen must be at least the line's own ideal width at the same size. Fails without the
    /// line's accessibility3 cap. Prints both widths for the PR.
    func testTheNextLineIsWideEnoughForItsWordsAtLargeText() async throws {
        for phone in Self.phones {
            for size: DynamicTypeSize in [.accessibility3, .accessibility4, .accessibility5] {
                let name = "\(phone.name) \(size)"
                let mounted = try mount(makeArticleModel(queued: true), size: phone.size, typeSize: size)
                defer { mounted.close() }
                let next = try await mounted.waitForNode("Next in \(name)") { $0.identifier == PlaybackQueueNextButton.identifier }
                let ideal = Self.hostedNextLine(size).sizeThatFits(in: CGSize(width: 2_000, height: 400)).width
                print("PlaybackQueueNext #5753 \(name): frame \(next.frame.width) pt, words need \(ideal) pt")
                XCTAssertGreaterThanOrEqual(next.frame.width + 0.5, ideal,
                                            "\(name): the Next line is \(next.frame.width) pt, its words need \(ideal) pt, so they are cut")
            }
        }
    }

    /// #5753: the Next line stops growing at accessibility3, like the icon row above it.
    func testTheNextLineStopsGrowingAtAccessibility3() {
        func height(_ size: DynamicTypeSize) -> CGFloat {
            Self.hostedNextLine(size, fixedWidth: false).sizeThatFits(in: CGSize(width: 331, height: 2_000)).height
        }
        let atThree = height(.accessibility3)
        let atFive = height(.accessibility5)
        print("PlaybackQueueNext #5753 line height: accessibility3 \(atThree) pt, accessibility5 \(atFive) pt")
        XCTAssertEqual(atFive, atThree, accuracy: 0.5, "the Next line grew from accessibility3 to accessibility5")
    }

    // MARK: - Helpers

    /// The dock's Next line alone, hosted at `size`. With `fixedWidth` it reports the width its words need on one line.
    private static func hostedNextLine(_ size: DynamicTypeSize, fixedWidth: Bool = true) -> UIHostingController<AnyView> {
        let line = PlaybackQueueNextButton(style: .line, queuedTitle: "The queued one", isDisabled: false) {}
            .environment(\.dynamicTypeSize, size)
        return UIHostingController(rootView: fixedWidth
            ? AnyView(line.fixedSize(horizontal: true, vertical: false))
            : AnyView(line))
    }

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
