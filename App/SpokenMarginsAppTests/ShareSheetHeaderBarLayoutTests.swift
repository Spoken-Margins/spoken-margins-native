@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #5314: the Share Margins sheet's heading and Cancel sat in the scroll content, so they scrolled away with a long list
/// (Test Desk look on #5180, `2609bc3`). They now sit in a pinned bar at the top of the sheet.
///
/// The sheet test opens the real sheet over a plain screen, scrolls its list to the bottom and checks the heading and
/// Cancel are still on screen above the list, and that Cancel still cancels the share. On the sheet before #5314 both
/// had scrolled off the top. The bar tests host the real bar in a window the width of the phone and hold it to the
/// Design's budgets: ≤ 100 pt upright at every size, ≤ 52 pt sideways, and with #5335's send bar ≤ 400 pt upright at
/// AX5 and ≤ 185 pt sideways, so the list keeps at least half the sheet.
@MainActor
final class ShareSheetHeaderBarLayoutTests: XCTestCase {
    /// iPhone 17 upright and sideways, and the narrowest iPhone upright.
    private static let uprightWidth: CGFloat = 402
    private static let narrowWidth: CGFloat = 375
    private static let sidewaysWidth: CGFloat = 874
    private static let uprightBudget: CGFloat = 100
    private static let sidewaysBudget: CGFloat = 52
    private static let uprightTogetherBudget: CGFloat = 400
    private static let sidewaysTogetherBudget: CGFloat = 185
    /// A long reply heading: the reply sheet has no Export and lets its heading take two lines.
    private static let replyHeading = "Share replies with Alexandra-Marie"
    /// The longest line `ShareReviewSteps.pinnedLine` returns, as `ShareSheetSendBarLayoutTests` uses it.
    private static let longestStep = "Play the episode for about 12 seconds so your friend hears 2 of these Margins at the exact moment. Sharing now may put them a few seconds off."

    private final class Frames {
        var header: CGRect = .zero
        var cancel: CGRect = .zero
        var sendBar: CGRect?
        var all: [CGRect] { [header, cancel] + (sendBar.map { [$0] } ?? []) }
    }

    // MARK: - The bar alone

    func testUprightTheBarStaysWithinTwoLinesAtEverySize() async throws {
        for width in [Self.uprightWidth, Self.narrowWidth] {
            for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
                for (heading, export) in [("Share Margins", true), (Self.replyHeading, false)] {
                    let what = "upright \(width) wide at \(size), \(heading)"
                    let frames = try await frames(heading: heading, offersExport: export, compactHeight: false, width: width, size: size)
                    XCTAssertLessThanOrEqual(frames.header.height, Self.uprightBudget, "\(what): the bar is \(frames.header.height) pt high")
                    assertCancelInsideTheBar(frames, width: width, what)
                }
            }
        }
    }

    func testSidewaysTheBarIsOneRowAtEverySize() async throws {
        for size in [DynamicTypeSize.large, .accessibility5] {
            for (heading, export) in [("Share Margins", true), (Self.replyHeading, false)] {
                let what = "sideways at \(size), \(heading)"
                let frames = try await frames(heading: heading, offersExport: export, compactHeight: true, width: Self.sidewaysWidth, size: size)
                XCTAssertLessThanOrEqual(frames.header.height, Self.sidewaysBudget, "\(what): the bar is \(frames.header.height) pt high")
                assertCancelInsideTheBar(frames, width: Self.sidewaysWidth, what)
            }
        }
    }

    // MARK: - With #5335's send bar

    /// Upright at AX5 the two pinned bars together leave the list at least half of the roughly 800 pt sheet.
    func testUprightAtTheLargestTextSizeBothBarsLeaveTheListHalfTheSheet() async throws {
        for (heading, export) in [("Share Margins", true), (Self.replyHeading, false)] {
            let frames = try await frames(heading: heading, offersExport: export, compactHeight: false, width: Self.uprightWidth,
                                          size: .accessibility5, sendBarMode: .tallAccessibility)
            let together = frames.header.height + (frames.sendBar?.height ?? 0)
            XCTAssertLessThanOrEqual(together, Self.uprightTogetherBudget,
                                     "upright at AX5, \(heading): header \(frames.header.height) pt + send bar \(frames.sendBar?.height ?? 0) pt")
        }
    }

    /// Sideways the sheet is about 370 pt high: the two bars together keep under half of it.
    func testSidewaysBothBarsLeaveTheListHalfTheSheet() async throws {
        for size in [DynamicTypeSize.large, .accessibility5] {
            let frames = try await frames(heading: "Share Margins", offersExport: true, compactHeight: true, width: Self.sidewaysWidth,
                                          size: size, sendBarMode: .compactHeight)
            let together = frames.header.height + (frames.sendBar?.height ?? 0)
            XCTAssertLessThanOrEqual(together, Self.sidewaysTogetherBudget,
                                     "sideways at \(size): header \(frames.header.height) pt + send bar \(frames.sendBar?.height ?? 0) pt")
        }
    }

    // MARK: - The real sheet

    /// The desk's failure: with a long list scrolled to its end, the heading and Cancel are still on screen above the
    /// list, and Cancel cancels the share (the model's flag that presents the sheet goes false).
    func testHeadingAndCancelStayOnScreenWithTheListScrolledToItsEnd() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let (model, library) = try makeModel()
        defer { try? FileManager.default.removeItem(at: library) }
        model.isSharingInterjectionsPresented = true
        let coordinator = Build23SharingCoordinator(model: model)
        let mounted = try mount(AnyView(HeaderBarSheetHost {
            Build23SenderSharingHost(coordinator: coordinator)
                .environmentObject(model)
        }))
        defer { mounted.close() }

        _ = try await mounted.waitForNode("the list's Share button") { $0.identifier == "build23.sender.review.share" }
        for margin in coordinator.snapshot.margins {
            coordinator.send(.setIncluded(id: margin.id, included: true))
        }
        try await settle(mounted.window)
        let scroll = try XCTUnwrap(largestVerticalScrollView(in: top(mounted.window).view), "no scroll view in the sheet")
        let end = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        XCTAssertGreaterThan(end + scroll.adjustedContentInset.top, 400, "the list is too short to scroll, so the test proves nothing")
        scroll.setContentOffset(CGPoint(x: 0, y: end), animated: false)
        try await settle(mounted.window)
        XCTAssertEqual(scroll.contentOffset.y, end, accuracy: 1, "the list did not stay scrolled to its end")

        // Where the list shows through, in the window: everything above it is the pinned top bar.
        let listTop = scroll.convert(CGPoint(x: 0, y: scroll.contentOffset.y + scroll.adjustedContentInset.top), to: nil).y
        let screen = mounted.window.bounds
        let nodes = mounted.nodes()
        for (name, id) in [("the heading", "build23.sender.heading"), ("Cancel", "build23.sender.cancel")] {
            let node = try XCTUnwrap(nodes.first { $0.identifier == id }, "no \(name) in the sheet")
            XCTAssertTrue(screen.contains(node.frame), "\(name) at \(node.frame) is off the screen \(screen) with the list at its end")
            XCTAssertLessThanOrEqual(node.frame.maxY, listTop + 1,
                                     "\(name) at \(node.frame) is in the list (it shows from y\(listTop)), so it scrolls with it")
        }

        XCTAssertTrue(mounted.press { $0.identifier == "build23.sender.cancel" }, "Cancel refused the tap")
        try await pollUntil(timeout: .seconds(10)) { !model.isSharingInterjectionsPresented }
        XCTAssertFalse(model.isSharingInterjectionsPresented, "Cancel at the end of the list did not cancel the share")
    }

    // MARK: - Mounting

    /// Mounts the bar (over #5335's send bar when `sendBarMode` is given) at `size` in a window `width` wide, and waits
    /// until every frame is placed and holds still for three passes; the deadline is only a ceiling.
    private func frames(heading: String, offersExport: Bool, compactHeight: Bool, width: CGFloat, size: DynamicTypeSize,
                        sendBarMode: ShareSheetBarLayout.Mode? = nil) async throws -> Frames {
        let frames = Frames()
        if sendBarMode != nil { frames.sendBar = .zero }
        let content = VStack(spacing: 0) {
            Build23SenderHeaderBar(heading: heading, offersExport: offersExport, exportEnabled: true,
                                   compactHeight: compactHeight, onExport: {}, onCancel: {})
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.header = $0 }
            Spacer(minLength: 0)
            if let mode = sendBarMode {
                Build23SenderSendBar(
                    mode: mode,
                    countText: ShareReviewCardWords.barCount(included: 5, total: 5),
                    waitCount: nil,
                    onStopWait: {}
                ) {
                    Build23PinnedStepLine(
                        step: ShareReviewSteps.Step(icon: .clock, text: Self.longestStep),
                        fullTypeSize: size,
                        lineLimit: mode.stepLineLimit
                    )
                } status: {
                    EmptyView()
                } primary: {
                    Button {} label: { Label("Share link", systemImage: "link") }
                        .filledActionButton()
                } secondary: {
                    Build23SendFileButton(isEnabled: true, identifier: "file", compact: mode != .standard) {}
                } caption: {
                    Build23FileNeedsAppCaption(linksOffered: true)
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.sendBar = $0 }
            }
        }
        .environment(\.dynamicTypeSize, size)
        .environment(\.verticalSizeClass, compactHeight ? .compact : .regular)

        // On before the window, so SwiftUI vends Cancel's element from the first layout.
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 1_600)
        window.overrideUserInterfaceStyle = .light
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }

        let mounted = MountedTree(window: window, previousKeyWindow: nil)
        var last: [CGRect] = []
        var steady = 0
        try await pollUntil(pollEvery: .milliseconds(30)) {
            window.layoutIfNeeded()
            frames.cancel = mounted.nodes().first { $0.identifier == "build23.sender.cancel" }?.frame ?? .zero
            let now = frames.all
            steady = !now.contains(where: { $0.isEmpty }) && now == last ? steady + 1 : 0
            last = now
            return steady >= 3
        }
        XCTAssertGreaterThanOrEqual(steady, 3, "Never settled: \(frames.all)")
        return frames
    }

    private func assertCancelInsideTheBar(_ frames: Frames, width: CGFloat, _ what: String,
                                          file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(frames.header.insetBy(dx: -1, dy: -1).contains(frames.cancel),
                      "\(what): Cancel \(frames.cancel) is outside the bar \(frames.header)", file: file, line: line)
        XCTAssertLessThanOrEqual(frames.cancel.maxX, width + 1, "\(what): Cancel ends off the screen: \(frames.cancel)", file: file, line: line)
    }

    private func makeModel() throws -> (Gate1AppModel, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let itemID = model.selectedItem.id
        let words = "This is the part where the argument turns, and I think it is worth hearing twice. "
            + "The evidence here is one study, and a small one, so I would hold it loosely."
        // Eight Margins, as the Design's look uses: with every card showing all its words (#4647) the list is long.
        model.selectedItem.interjections = (0..<8).map { index in
            Interjection(
                id: "margin-header-\(index)", itemId: itemID, sessionId: "session-header", targetType: .item, targetId: itemID,
                createdAt: Date(timeIntervalSince1970: TimeInterval(index + 1)), roughPercent: (index + 1) * 10,
                anchor: Anchor(anchorType: .text, startChar: index * 5, endChar: index * 5 + 5,
                               anchorBefore: "Before \(index)", anchorAfter: "After \(index)"),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: "\(index + 1). \(words)",
                cleanedTranscript: nil, displayText: nil, status: "active")
        }
        return (model, root)
    }

    private func mount(_ view: AnyView) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = scene.screen.bounds
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    /// Waits on the state, not the clock: every presentation done moving, then the sheet's scroll view at rest (the same
    /// offset, insets and content size on three reads in a row).
    private func settle(_ window: UIWindow) async throws {
        try await pollUntil(timeout: .seconds(20)) {
            presentationChain(window).allSatisfy { !$0.isBeingPresented && !$0.isBeingDismissed && $0.transitionCoordinator == nil }
        }
        var last = ""
        var sameReads = 0
        try await pollUntil(timeout: .seconds(10), pollEvery: .milliseconds(50)) {
            window.layoutIfNeeded()
            let scroll = largestVerticalScrollView(in: top(window).view)
            let reading = scroll.map { "\($0.contentOffset) \($0.adjustedContentInset) \($0.contentSize)" } ?? "none"
            sameReads = reading == last ? sameReads + 1 : 0
            last = reading
            return sameReads >= 2
        }
    }

    private func largestVerticalScrollView(in view: UIView) -> UIScrollView? {
        var found: [UIScrollView] = []
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled, scroll.bounds.height > 200 { found.append(scroll) }
            view.subviews.forEach(walk)
        }
        walk(view)
        return found.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }
}

@MainActor
private func presentationChain(_ window: UIWindow) -> [UIViewController] {
    var found: [UIViewController] = []
    var next = window.rootViewController
    while let controller = next {
        found.append(controller)
        next = controller.presentedViewController
    }
    return found
}

@MainActor
private func top(_ window: UIWindow) -> UIViewController {
    presentationChain(window).last ?? UIViewController()
}

/// A plain screen behind, with Share Margins presented over it once it appears, as the app presents it.
private struct HeaderBarSheetHost<Sheet: View>: View {
    @ViewBuilder let sheet: () -> Sheet
    @State private var shown = false

    var body: some View {
        Color(uiColor: .systemGroupedBackground)
            .ignoresSafeArea()
            .sheet(isPresented: $shown) { sheet() }
            .onAppear { shown = true }
    }
}
