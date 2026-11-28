@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway look version, never merged: prints SMSHOT/SMNODE lines. #5313: back from the system share sheet, Share Margins drew a blank band of about 100 pt above its heading and no
/// Margin cards under "Show Margins" until the next drag. The sheet is mounted in a window and presented over a plain
/// screen, as the app presents it; the file is sent from the recipient preview through its real button, the system
/// sheet is closed the way its X closes it, and the list is then measured.
@MainActor
final class ShareSheetReturnLayoutTests: XCTestCase {
    /// The listener scrolled down the list, previewed, sent the file and closed the system sheet: the list is back at
    /// its top, with the heading where the sheet opened it.
    func testTheListOpensAtItsTopBackFromTheSystemShareSheet() async throws {
        try await sendFileAndComeBack(scrolledFirst: true)
    }

    /// The desk's path (#5313 repro attempt): the list at its top, preview, send the file, close the system sheet.
    func testTheListIsDrawnFromItsTopWhenItWasNeverScrolled() async throws {
        try await sendFileAndComeBack(scrolledFirst: false)
    }

    private func sendFileAndComeBack(scrolledFirst: Bool) async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let name = scrolledFirst ? "scrolled" : "top"
        let model = try makeModel()
        let coordinator = Build23SharingCoordinator(model: model)
        let mounted = try mount(AnyView(ReturnLayoutSheetHost {
            Build23SenderSharingExperience(coordinator: coordinator)
                .environmentObject(model)
        }))
        defer { mounted.close() }

        _ = try await mounted.waitForNode("the list's Share button") { $0.identifier == "build23.sender.review.share" }
        for margin in coordinator.snapshot.margins {
            coordinator.send(.setIncluded(id: margin.id, included: true))
        }
        coordinator.send(.setPrivateSharingRightsConfirmed(true))
        try await settle(mounted.window)
        let opened = try listGeometry(mounted)
        log("\(name)-1-list", mounted, opened)
        XCTAssertEqual(opened.offsetFromTop, 0, accuracy: 1, "\(name): the list did not open at its top")
        XCTAssertGreaterThan(opened.drawnCards, 0, "\(name): no card drawn as the list opened, so the drawn-card check is blind")

        if scrolledFirst {
            let scroll = opened.scroll
            let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            XCTAssertGreaterThan(bottom, 200, "\(name): the list is too short to scroll, so the test proves nothing")
            scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
            try await settle(mounted.window)
            log("\(name)-2-scrolled", mounted, try listGeometry(mounted))
        }

        coordinator.send(.buildRecipientPreview)
        try await waitForSharingPreview(coordinator)
        XCTAssertEqual(coordinator.snapshot.previewState, .ready, "\(name): the preview never got ready")
        let count = coordinator.snapshot.selectionSummary.packetCount
        // "Send as a file" in a build that makes links, the main "Share N" without them: both send the previewed file.
        let sendsFile: (AccessibilityNode) -> Bool = {
            $0.identifier == "build23.sender.share.present" || ($0.identifier == nil && $0.label == "Share \(count)")
        }
        _ = try await mounted.waitForNode("the preview's file send", sendsFile)
        try await settle(mounted.window)
        log("\(name)-3-preview", mounted, try? listGeometry(mounted))

        XCTAssertTrue(mounted.activate(sendsFile), "\(name): the preview's file send refused the tap")
        try await pollUntil(timeout: .seconds(20)) { activityController(in: mounted.window) != nil }
        try await settle(mounted.window)
        let activity = try XCTUnwrap(activityController(in: mounted.window), "\(name): the system share sheet never came up")
        XCTAssertEqual(coordinator.snapshot.stage, .share)

        // The system sheet's X dismisses the activity controller itself.
        activity.dismiss(animated: true)
        try await pollUntil(timeout: .seconds(20)) {
            coordinator.snapshot.stage == .review && activityController(in: mounted.window) == nil
        }
        XCTAssertEqual(coordinator.snapshot.stage, .review, "\(name): closing the system sheet did not go back to the list")
        try await settle(mounted.window)

        let back = try listGeometry(mounted)
        log("\(name)-4-back", mounted, back)
        XCTAssertEqual(back.offsetFromTop, 0, accuracy: 1, "\(name): back from the system sheet, the list is not at its top")
        XCTAssertEqual(back.headingBelowTop, opened.headingBelowTop, accuracy: 1,
                       "\(name): back from the system sheet, the heading moved: a band above it")
        XCTAssertGreaterThan(back.drawnCards, 0, "\(name): back from the system sheet, no Margin card is drawn")
    }

    // MARK: - Measuring

    private struct ListGeometry {
        let scroll: UIScrollView
        /// How far the content is scrolled from its resting top; negative is a band above it.
        let offsetFromTop: CGFloat
        /// The heading's top below the scroll view's visible top.
        let headingBelowTop: CGFloat
        /// Margin cards with a drawn frame inside the visible part of the list.
        let drawnCards: Int
    }

    private func listGeometry(_ mounted: MountedTree) throws -> ListGeometry {
        let sheet = top(mounted.window).view!
        let scroll = try XCTUnwrap(largestVerticalScrollView(in: sheet), "no scroll view in the sheet")
        let visibleTop = scroll.convert(CGPoint(x: 0, y: scroll.contentOffset.y + scroll.adjustedContentInset.top), to: nil).y
        let visibleBottom = scroll.convert(
            CGPoint(x: 0, y: scroll.contentOffset.y + scroll.bounds.height - scroll.adjustedContentInset.bottom), to: nil
        ).y
        let nodes = mounted.nodes()
        let heading = try XCTUnwrap(nodes.first { $0.identifier == "build23.sender.heading" }, "no heading")
        let cards = nodes.filter { node in
            (node.identifier ?? "").hasPrefix("build23.sender.margin.card.") && node.frame.minY < visibleBottom
                && node.frame.maxY > visibleTop
        }
        return ListGeometry(
            scroll: scroll,
            offsetFromTop: scroll.contentOffset.y + scroll.adjustedContentInset.top,
            headingBelowTop: heading.frame.minY - visibleTop,
            drawnCards: drawnCount(cards, in: scroll)
        )
    }

    /// Cards with dark text drawn inside their frame. The accessibility tree kept the cards the band left undrawn, so
    /// only the picture tells (the window is held in light appearance, where the sheet is light and its words dark).
    private func drawnCount(_ cards: [AccessibilityNode], in scroll: UIScrollView) -> Int {
        guard let window = scroll.window, !cards.isEmpty else { return 0 }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let cgImage = image.cgImage, let data = cgImage.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data) else { return 0 }
        let perPixel = cgImage.bitsPerPixel / 8
        func isDark(_ x: Int, _ y: Int) -> Bool {
            guard x >= 0, y >= 0, x < cgImage.width, y < cgImage.height else { return false }
            let offset = y * cgImage.bytesPerRow + x * perPixel
            // Red, green and blue in either byte order: dark text is low in all three.
            return Int(bytes[offset]) + Int(bytes[offset + 1]) + Int(bytes[offset + 2]) < 3 * 110
        }
        return cards.filter { card in
            let frame = card.frame.intersection(window.bounds)
            guard !frame.isNull else { return false }
            return stride(from: Int(frame.minY), to: Int(frame.maxY), by: 2).contains { y in
                stride(from: Int(frame.minX), to: Int(frame.maxX), by: 2).contains { x in isDark(x, y) }
            }
        }.count
    }

    private func log(_ name: String, _ mounted: MountedTree, _ geometry: ListGeometry?) {
        shot(name, mounted.window)
        guard let geometry else { return print("SMNODE \(name) no list") }
        let scroll = geometry.scroll
        print("SMNODE \(name) scroll=\(ObjectIdentifier(scroll).hashValue) offset=\(scroll.contentOffset.y) "
              + "inset=\(scroll.adjustedContentInset) size=\(scroll.contentSize) bounds=\(scroll.bounds) "
              + "fromTop=\(geometry.offsetFromTop) heading=\(geometry.headingBelowTop) cards=\(geometry.drawnCards)")
    }

    private func shot(_ name: String, _ window: UIWindow) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.jpegData(compressionQuality: 0.6)?.base64EncodedString() else { return }
        let chunk = 8000
        let count = (data.count + chunk - 1) / chunk
        var start = data.startIndex
        for index in 1...count {
            let end = data.index(start, offsetBy: chunk, limitedBy: data.endIndex) ?? data.endIndex
            print("SMSHOT \(name) \(index)/\(count) \(data[start..<end])")
            start = end
        }
    }

    // MARK: - Fixtures

    private func makeModel() throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let itemID = model.selectedItem.id
        let words = "This is the part where the argument turns, and I think it is worth hearing twice. "
            + "The evidence here is one study, and a small one, so I would hold it loosely."
        model.selectedItem.interjections = (0..<6).map { index in
            Interjection(
                id: "margin-return-\(index)", itemId: itemID, sessionId: "session-return", targetType: .item, targetId: itemID,
                createdAt: Date(timeIntervalSince1970: TimeInterval(index + 1)), roughPercent: (index + 1) * 12,
                anchor: Anchor(anchorType: .text, startChar: index * 5, endChar: index * 5 + 5,
                               anchorBefore: "Before \(index)", anchorAfter: "After \(index)"),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: "\(index + 1). \(words)",
                cleanedTranscript: nil, displayText: nil, status: "active")
        }
        return model
    }

    // MARK: - Mounting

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
    /// offset, insets and content size on three reads in a row). The band stayed until a drag, so a rest is the result.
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

@MainActor
private func activityController(in window: UIWindow) -> UIActivityViewController? {
    func find(_ controller: UIViewController) -> UIActivityViewController? {
        if let activity = controller as? UIActivityViewController { return activity }
        return controller.children.lazy.compactMap(find).first
    }
    return presentationChain(window).lazy.compactMap(find).first
}

/// A plain screen behind, with Share Margins presented over it once it appears, as the app presents it.
private struct ReturnLayoutSheetHost<Sheet: View>: View {
    @ViewBuilder let sheet: () -> Sheet
    @State private var shown = false

    var body: some View {
        Color(uiColor: .systemGroupedBackground)
            .ignoresSafeArea()
            .sheet(isPresented: $shown) { sheet() }
            .onAppear { shown = true }
    }
}
