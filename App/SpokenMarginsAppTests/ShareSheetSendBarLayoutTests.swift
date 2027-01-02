@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #5335: at AX5 on an iPhone 17 the Share Margins sheet's pinned send bar took two thirds of the screen, and a long
/// Margin showed four lines at a time (Test Desk, `main` 6288d39). These host the real bar with its real parts (the
/// longest step line, the count, a filled Share link and Send as a file) in a window the width of the phone, upright or
/// sideways, and read its height and where its two buttons landed.
///
/// The budgets are the Design's: upright at AX5 the bar stays within 300 pt, well under half the roughly 800 pt sheet;
/// sideways it stays within 130 pt of the roughly 370 pt sheet. The bar before #5335 is `.standard`, so the fail run for
/// "fails on 6288d39" is the same mount in `.standard` at AX5, which must break the upright budget.
@MainActor
final class ShareSheetSendBarLayoutTests: XCTestCase {
    /// iPhone 17 upright and sideways.
    private static let uprightWidth: CGFloat = 402
    private static let sidewaysWidth: CGFloat = 874
    private static let uprightBudget: CGFloat = 300
    private static let sidewaysBudget: CGFloat = 130
    /// The longest line `ShareReviewSteps.pinnedLine` returns (`ShareReviewStepsTests.testThePinnedLineByCountAndPlayback`).
    private static let longestStep = "Play the episode for about 12 seconds so your friend hears 2 of these Margins at the exact moment. Sharing now may put them a few seconds off."

    private final class Frames {
        var bar: CGRect = .zero
        var shareLink: CGRect = .zero
        var sendFile: CGRect = .zero
        var all: [CGRect] { [bar, shareLink, sendFile] }
    }

    /// Mounts the bar in `mode` at `size` in a window `width` wide, and waits until the bar and both buttons are placed
    /// and hold still for three passes; the deadline is only a ceiling.
    /// The longest status lines the bar was handed at once: the companion-file note and the play check's longest
    /// warning, heading and remedy (#5411).
    private static var longestStatusLines: ShareLinkStatusLines {
        let warnings = ShareLinkPlayCheck.Reason.allCases.compactMap { ShareLinkPlayCheck.line(for: .problem($0)) }
        let longest = warnings.max { ($0.heading + ($0.remedy ?? "")).count < ($1.heading + ($1.remedy ?? "")).count }
        return ShareLinkStatusLines(
            state: .idle,
            companionNote: "This has no public web page, so the file goes in the same message as the link.",
            playCheckLine: longest
        )
    }

    private func frames(mode: ShareSheetBarLayout.Mode, width: CGFloat, size: DynamicTypeSize,
                        withStatusLines: Bool = false, linkIsWorking: Bool? = nil,
                        scheme: ColorScheme = .light) async throws -> Frames {
        let frames = Frames()
        let content = VStack(spacing: 0) {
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
                if withStatusLines {
                    Self.longestStatusLines
                }
            } primary: {
                Button {} label: {
                    if let linkIsWorking {
                        ShareLinkButtonLabel(isWorking: linkIsWorking)
                    } else {
                        Label("Share link", systemImage: "link")
                    }
                }
                    .filledActionButton()
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.shareLink = $0 }
            } secondary: {
                Build23SendFileButton(isEnabled: true, identifier: "file", compact: mode != .standard) {}
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.sendFile = $0 }
            } caption: {
                Build23FileNeedsAppCaption(linksOffered: true)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.bar = $0 }
            Spacer(minLength: 0)
        }
        .environment(\.dynamicTypeSize, size)
        .environment(\.colorScheme, scheme)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 1_600)
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }

        var last: [CGRect] = []
        var steady = 0
        try await pollUntil(pollEvery: .milliseconds(30)) {
            window.layoutIfNeeded()
            let now = frames.all
            steady = !now.contains(where: { $0.isEmpty }) && now == last ? steady + 1 : 0
            last = now
            return steady >= 3
        }
        XCTAssertGreaterThanOrEqual(steady, 3, "Never settled: \(frames.all)")
        return frames
    }

    private func assertButtonsInsideTheBar(_ frames: Frames, width: CGFloat, _ what: String,
                                           file: StaticString = #filePath, line: UInt = #line) {
        let bar = frames.bar.insetBy(dx: -1, dy: -1)
        for (name, frame) in [("Share link", frames.shareLink), ("Send as a file", frames.sendFile)] {
            XCTAssertTrue(bar.contains(frame), "\(what): \(name) \(frame) is outside the bar \(frames.bar)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(frame.minX, -1, "\(what): \(name) starts off the screen: \(frame)", file: file, line: line)
            XCTAssertLessThanOrEqual(frame.maxX, width + 1, "\(what): \(name) ends off the screen: \(frame)", file: file, line: line)
        }
    }

    /// The desk's failure: upright at AX5 the list keeps over half the sheet, and both buttons stay in the bar. The
    /// link's status lines are handed to the bar too: drawn in it, they broke the budget on their own (#5411).
    func testUprightAtTheLargestTextSizeTheBarLeavesTheListMostOfTheSheet() async throws {
        let frames = try await frames(mode: .tallAccessibility, width: Self.uprightWidth, size: .accessibility5, withStatusLines: true)
        XCTAssertLessThanOrEqual(frames.bar.height, Self.uprightBudget, "the send bar is \(frames.bar.height) pt high at AX5")
        assertButtonsInsideTheBar(frames, width: Self.uprightWidth, "upright, AX5")
    }

    /// Sideways the sheet is about 370 pt high: the bar stays short at the default size and at AX5.
    func testSidewaysTheBarStaysShortAtEverySize() async throws {
        for size in [DynamicTypeSize.large, .accessibility5] {
            let frames = try await frames(mode: .compactHeight, width: Self.sidewaysWidth, size: size, withStatusLines: true)
            XCTAssertLessThanOrEqual(frames.bar.height, Self.sidewaysBudget, "sideways at \(size) the bar is \(frames.bar.height) pt high")
            assertButtonsInsideTheBar(frames, width: Self.sidewaysWidth, "sideways, \(size)")
        }
    }

    /// The fail run: the bar as it was before #5335 (`.standard`, the caption in it, nothing capped) breaks the upright
    /// budget at AX5. If this passes under the budget, the budget no longer tells the two bars apart.
    func testTheBarBefore5335BreaksTheUprightBudgetAtTheLargestTextSize() async throws {
        let frames = try await frames(mode: .standard, width: Self.uprightWidth, size: .accessibility5)
        XCTAssertGreaterThan(frames.bar.height, Self.uprightBudget, "the old bar is only \(frames.bar.height) pt high at AX5")
    }

    /// #6905: the Share link button grew, from about 90 to 120 px high, while it read "Making link…". The real label in
    /// the real bar has one frame before and during, and Send as a file stays put, in each layout and text size.
    func testTheShareLinkButtonKeepsItsFrameWhileTheLinkIsMade() async throws {
        let cases: [(ShareSheetBarLayout.Mode, CGFloat, DynamicTypeSize)] = [
            (.standard, Self.uprightWidth, .large),
            (.standard, Self.uprightWidth, .xxxLarge),
            (.tallAccessibility, Self.uprightWidth, .accessibility5),
            (.compactHeight, Self.sidewaysWidth, .large),
            (.compactHeight, Self.sidewaysWidth, .accessibility5),
        ]
        for (mode, width, size) in cases {
            for scheme in [ColorScheme.light, .dark] {
                let idle = try await frames(mode: mode, width: width, size: size, linkIsWorking: false, scheme: scheme)
                let working = try await frames(mode: mode, width: width, size: size, linkIsWorking: true, scheme: scheme)
                let what = "\(mode) at \(size), \(scheme)"
                XCTAssertEqual(working.shareLink, idle.shareLink, "\(what): Share link changed while making the link")
                XCTAssertEqual(working.sendFile, idle.sendFile, "\(what): Send as a file moved")
            }
        }
    }

    /// Making room for the spinner must not make the resting button taller than a plain "Share link" one.
    func testTheRestingShareLinkButtonIsNoTallerThanAPlainOne() async throws {
        let plain = try await frames(mode: .standard, width: Self.uprightWidth, size: .large)
        let resting = try await frames(mode: .standard, width: Self.uprightWidth, size: .large, linkIsWorking: false)
        XCTAssertEqual(resting.shareLink.height, plain.shareLink.height, accuracy: 0.5)
    }

    /// #6905: while the link is made the button was disabled, so its fill went pale and the spinner could hardly be
    /// seen. Busy it keeps the full fill; blocked for another reason it still looks blocked.
    func testTheBusyShareLinkButtonKeepsItsFullColour() async throws {
        for scheme in [UIUserInterfaceStyle.light, .dark] {
            let idle = try await fill(isWorking: false, isBlocked: false, style: scheme)
            let busy = try await fill(isWorking: true, isBlocked: true, style: scheme)
            let blocked = try await fill(isWorking: false, isBlocked: true, style: scheme)
            XCTAssertEqual(busy, idle, "style \(scheme.rawValue): the busy button is dimmed")
            XCTAssertNotEqual(blocked, idle, "style \(scheme.rawValue): a blocked button looks tappable, or the sample misses the fill")
        }
    }

    /// The button's fill colour, sampled inside its leading end, clear of the words.
    private func fill(isWorking: Bool, isBlocked: Bool, style: UIUserInterfaceStyle) async throws -> [UInt8] {
        var button: CGRect = .zero
        let content = VStack {
            ShareLinkButton(isWorking: isWorking, isBlocked: isBlocked) {}
                .controlSize(.large)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { button = $0 }
            Spacer(minLength: 0)
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: Self.uprightWidth, height: 200)
        window.overrideUserInterfaceStyle = style
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }
        try await pollUntil(pollEvery: .milliseconds(30)) {
            window.layoutIfNeeded()
            return !button.isEmpty
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let point = CGPoint(x: button.minX + 8, y: button.midY)
        let pixel = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: format).image { context in
            context.cgContext.translateBy(x: -point.x, y: -point.y)
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let image = try XCTUnwrap(pixel.cgImage)
        var rgba = [UInt8](repeating: 0, count: 4)
        let bitmap = try XCTUnwrap(CGContext(
            data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return rgba
    }

    /// #5411: in a Debug build the "Create recipient test session" bar is pinned under the send bar. At AX5 its label
    /// wrapped to about 300 pt, and the review and preview steps kept a scroll area about 30 pt high on an 874 pt
    /// iPhone (Test Desk, #5408 head 5f706e4), with "Back to selection" behind the bars. This stacks both real bars,
    /// with the review step's count (the preview step's bar has fewer rows), under a scroll area in a sheet as high as
    /// the desk's: it starts at y54 and ends above the 34 pt home indicator. The scroll area keeps a third of the screen.
    func testUprightAtTheLargestTextSizeTheDebugToolLeavesAThirdOfTheScreenToScroll() async throws {
        let screenHeight: CGFloat = 874
        let sheetTop: CGFloat = 54
        let homeIndicator: CGFloat = 34
        let frames = Frames()
        var scrollArea: CGRect = .zero
        var tool: CGRect = .zero
        let size = DynamicTypeSize.accessibility5
        let mode = ShareSheetBarLayout.mode(accessibilityTextSize: true, compactHeight: false)
        let content = VStack(spacing: 0) {
            Color.clear
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { scrollArea = $0 }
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
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.shareLink = $0 }
            } secondary: {
                Build23SendFileButton(isEnabled: true, identifier: "file", compact: true) {}
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.sendFile = $0 }
            } caption: {
                Build23FileNeedsAppCaption(linksOffered: true)
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.bar = $0 }
            Build23RecipientTestToolBar {}
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tool = $0 }
            Color.clear.frame(height: homeIndicator)
        }
        .environment(\.dynamicTypeSize, size)
        .environment(\.verticalSizeClass, .regular)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: Self.uprightWidth, height: screenHeight - sheetTop)
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }

        var last: [CGRect] = []
        var steady = 0
        try await pollUntil(pollEvery: .milliseconds(30)) {
            window.layoutIfNeeded()
            let now = frames.all + [scrollArea, tool]
            steady = !now.contains(where: { $0.isEmpty }) && now == last ? steady + 1 : 0
            last = now
            return steady >= 3
        }
        XCTAssertGreaterThanOrEqual(steady, 3, "Never settled: \(frames.all), scroll \(scrollArea), tool \(tool)")
        XCTAssertGreaterThanOrEqual(
            scrollArea.height, screenHeight / 3,
            "at AX5 the scroll area is \(scrollArea.height) pt: send bar \(frames.bar.height) pt, Debug tool \(tool.height) pt"
        )
        assertButtonsInsideTheBar(frames, width: Self.uprightWidth, "upright, AX5, with the Debug tool")
    }

    /// #5411: in the capped modes the status lines sit at the top of the scrolling content. A play-check warning there
    /// counts as on screen only while it is scrolled into view; counted while scrolled away, the checker would skip the
    /// banner and the sender would see the warning nowhere. This mounts the real lines above a long list, scrolls away
    /// and back, and reads what the checker counts.
    func testAPlayCheckLineInTheListCountsAsDrawnOnlyWhileScrolledIntoView() async throws {
        let linkID = "look-5411-\(UUID().uuidString)"
        let checker = ShareLinkPlayChecker.shared
        let warning = try XCTUnwrap(ShareLinkPlayCheck.line(for: .problem(.audioFormat)))
        let content = ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                ShareLinkStatusLines(state: .idle, companionNote: nil, playCheckLine: warning, playCheckLinkID: linkID,
                                     inScrollingContent: true)
                Color.clear.frame(height: 3_000)
            }
            .padding(20)
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: Self.uprightWidth, height: 600)
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
            checker.lineHidden(linkID)
        }

        try await pollUntil { window.layoutIfNeeded(); return checker.isLineDrawn(for: linkID) }
        XCTAssertTrue(checker.isLineDrawn(for: linkID), "the line at the top of the list never counted as drawn")

        func scroll() throws -> UIScrollView {
            func find(_ view: UIView) -> UIScrollView? {
                if let scroll = view as? UIScrollView { return scroll }
                return view.subviews.lazy.compactMap(find).first
            }
            return try XCTUnwrap(window.rootViewController.flatMap { find($0.view) }, "no scroll view")
        }
        try scroll().setContentOffset(CGPoint(x: 0, y: 2_000), animated: false)
        try await pollUntil { window.layoutIfNeeded(); return !checker.isLineDrawn(for: linkID) }
        XCTAssertFalse(checker.isLineDrawn(for: linkID), "scrolled away, the line still counted as drawn: the banner is skipped")

        // Back to the very top: `.zero` is not the top when the scroll view keeps a content inset, and left the line
        // under it on the hosted run of c558596.
        let scrollView = try scroll()
        scrollView.setContentOffset(CGPoint(x: 0, y: -scrollView.adjustedContentInset.top), animated: false)
        try await pollUntil { window.layoutIfNeeded(); return checker.isLineDrawn(for: linkID) }
        XCTAssertTrue(checker.isLineDrawn(for: linkID), "scrolled back, the line did not count as drawn")
    }

    /// #5411, audit on c558596: in the capped modes the takedown line sits in the scrolling content, and the notice is
    /// cleared for good once the line is seen. A non-lazy stack lays out every row, below the fold included, so the line
    /// must count as seen only once it is scrolled into view, never merely on appearing. This puts the line below a
    /// screen of content, waits for the layout to settle, checks it was not counted, then scrolls to it.
    func testATakedownLineInTheListCountsAsSeenOnlyOnceScrolledIntoView() async throws {
        final class Seen { var count = 0 }
        let seen = Seen()
        let content = ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Color.clear.frame(height: 3_000)
                ShareLinkStatusLines(state: .idle, companionNote: nil, showsTakedownNotice: true,
                                     onTakedownNoticeDrawn: { seen.count += 1 }, inScrollingContent: true)
                Color.clear.frame(height: 600)
            }
            .padding(20)
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: Self.uprightWidth, height: 600)
        let host = UIHostingController(rootView: content)
        host.safeAreaRegions = []
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKeyAndVisible()
        }

        func find(_ view: UIView) -> UIScrollView? {
            if let scroll = view as? UIScrollView { return scroll }
            return view.subviews.lazy.compactMap(find).first
        }
        // Settled: the scroll view holds all of its content and its size holds still for three passes.
        var lastSize: CGSize = .zero
        var steady = 0
        try await pollUntil(pollEvery: .milliseconds(30)) {
            window.layoutIfNeeded()
            let size = find(host.view)?.contentSize ?? .zero
            steady = size.height > 3_000 && size == lastSize ? steady + 1 : 0
            lastSize = size
            return steady >= 3
        }
        let scrollView = try XCTUnwrap(find(host.view), "no scroll view")
        XCTAssertEqual(seen.count, 0, "the takedown line below the fold counted as seen: it would be cleared unseen")

        scrollView.setContentOffset(CGPoint(x: 0, y: 2_900), animated: false)
        try await pollUntil { window.layoutIfNeeded(); return seen.count > 0 }
        XCTAssertGreaterThan(seen.count, 0, "scrolled into view, the takedown line never counted as seen")
    }

    /// Upright at the default size the bar is the one sent before #5335: its buttons stay in it.
    func testUprightAtTheDefaultSizeTheBarKeepsBothButtons() async throws {
        let frames = try await frames(mode: .standard, width: Self.uprightWidth, size: .large)
        assertButtonsInsideTheBar(frames, width: Self.uprightWidth, "upright, default size")
    }
}
