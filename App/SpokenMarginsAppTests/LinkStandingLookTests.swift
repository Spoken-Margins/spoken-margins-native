@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#1728): draws Share Margins for a paused, ended and once-reported sender into the test log
/// as PNGs, so a session that may not boot a simulator can look at them. Each picture is printed as base64 lines
/// `SMSHOT <name> <i>/<n> <data>`, with `SMNODE` lines giving the controls' identifiers, labels, hints and frames.
@MainActor
final class LinkStandingLookTests: XCTestCase {
    private enum Seed: String { case paused, pausedNoDate, ended, notice }

    func testPausedReviewAndPreview() async throws {
        try await look(.paused, size: ("default", .large), preview: true)
    }

    func testPausedAX5() async throws {
        try await look(.paused, size: ("ax5", .accessibilityExtraExtraExtraLarge), preview: false)
    }

    func testPausedSideways() async throws {
        try await look(.paused, size: ("default", .large), preview: false, sideways: true)
    }

    func testEnded() async throws {
        try await look(.ended, size: ("default", .large), preview: false)
    }

    func testPausedNoDate() async throws {
        try await look(.pausedNoDate, size: ("default", .large), preview: false)
    }

    func testNotice() async throws {
        try await look(.notice, size: ("default", .large), preview: false)
    }

    private func seed(_ seed: Seed) {
        let memory = ShareLinkStandingMemory.standard
        let notices = ShareLinkTakedownNoticeStore()
        notices.clear()
        switch seed {
        case .paused:
            memory.record(ShareLinkSenderStanding(permit: nil, sharingPausedUntil: Date().addingTimeInterval(7 * 86_400), sharingEnded: false, hasTakedownNotice: false))
        case .pausedNoDate:
            memory.clear()
            memory.recordUploadPaused()
        case .ended:
            memory.record(ShareLinkSenderStanding(permit: nil, sharingPausedUntil: nil, sharingEnded: true, hasTakedownNotice: false))
        case .notice:
            memory.clear()
            notices.setPending()
        }
    }

    private func look(_ which: Seed, size: (String, UIContentSizeCategory), preview: Bool, sideways: Bool = false) async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        seed(which)
        defer {
            ShareLinkStandingMemory.standard.clear()
            ShareLinkTakedownNoticeStore().clear()
        }
        let model = try makeModel()
        let coordinator = Build23SharingCoordinator(model: model)
        let view = SheetHost {
            Build23SenderSharingExperience(coordinator: coordinator)
                .environmentObject(model)
        }
        let mounted = try mount(AnyView(view), size: size.1, sideways: sideways)
        defer { mounted.close() }
        let name = "\(which.rawValue)-\(size.0)\(sideways ? "-sideways" : "")"

        _ = try await mounted.waitForNode("\(name) review") { $0.identifier == "build23.sender.review.share" }
        for margin in coordinator.snapshot.margins {
            coordinator.send(.setIncluded(id: margin.id, included: true))
        }
        coordinator.send(.setPrivateSharingRightsConfirmed(true))
        print("SMNODE \(name) stage=\(coordinator.snapshot.stage) showsList=\(coordinator.snapshot.showsList)")
        try await settle(mounted.window)
        try await pollUntil(timeout: .seconds(10)) {
            mounted.nodes().contains { $0.identifier == "build23.sender.review.share.file" }
        }
        try await settle(mounted.window)
        try await shots("\(name)-1-review", mounted)
        guard preview else { return }

        coordinator.send(.buildRecipientPreview)
        try await waitForSharingPreview(coordinator)
        XCTAssertEqual(coordinator.snapshot.previewState, .ready, "\(name): the preview never got ready")
        _ = try await mounted.waitForNode("\(name) preview") { $0.identifier == "build23.sender.share.present" }
        try await settle(mounted.window)
        try await shots("\(name)-2-preview", mounted)
    }

    /// The screen as it opens, then scrolled to the end.
    private func shots(_ name: String, _ mounted: MountedTree) async throws {
        dumpNodes(name, mounted)
        shot("\(name)-a-open", mounted.window)
        guard let scroll = verticalScrollViews(in: top(mounted.window).view).first else {
            return print("SMNODE \(name) no scroll view scrolls")
        }
        let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        try await settle(mounted.window)
        dumpNodes("\(name)-end", mounted)
        shot("\(name)-b-end", mounted.window)
        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
        try await settle(mounted.window)
        dumpNodes("\(name)-top", mounted)
        shot("\(name)-c-top", mounted.window)
    }

    // MARK: - Fixtures

    private func makeModel() throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let itemID = model.selectedItem.id
        let words = [
            "This is the part where the argument turns, and I think it is worth hearing twice.",
            "I disagree with this a little: the evidence here is one study, and a small one.",
        ]
        model.selectedItem.interjections = words.enumerated().map { index, transcript in
            Interjection(
                id: "margin-look-\(index)", itemId: itemID, sessionId: "session-look", targetType: .item, targetId: itemID,
                createdAt: Date(timeIntervalSince1970: TimeInterval(index + 1)), roughPercent: (index + 1) * 20,
                anchor: Anchor(anchorType: .text, startChar: index * 5, endChar: index * 5 + 5,
                               anchorBefore: "Before \(index)", anchorAfter: "After \(index)"),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "transcribed", transcript: transcript,
                cleanedTranscript: nil, displayText: nil, status: "active")
        }
        return model
    }

    // MARK: - Drawing

    private func mount(_ view: AnyView, size: UIContentSizeCategory, sideways: Bool) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let bounds = scene.screen.bounds
        window.frame = sideways ? CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width) : bounds
        window.traitOverrides.preferredContentSizeCategory = size
        if sideways { window.traitOverrides.verticalSizeClass = .compact }
        var root = AnyView(view.environment(\.dynamicTypeSize, DynamicTypeSize(size) ?? .large))
        if sideways { root = AnyView(root.environment(\.verticalSizeClass, .compact)) }
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

    /// Waits for every presentation to finish moving, then one more run loop for the last frame.
    private func settle(_ window: UIWindow) async throws {
        try await pollUntil(timeout: .seconds(10)) {
            chain(window).allSatisfy { !$0.isBeingPresented && !$0.isBeingDismissed && $0.transitionCoordinator == nil }
        }
        try await Task.sleep(for: .milliseconds(600))
        window.layoutIfNeeded()
    }

    private func shot(_ name: String, _ window: UIWindow) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let data = image.pngData()?.base64EncodedString() else { return XCTFail("\(name): no PNG") }
        let chunk = 8000
        let count = (data.count + chunk - 1) / chunk
        var start = data.startIndex
        for index in 1...count {
            let end = data.index(start, offsetBy: chunk, limitedBy: data.endIndex) ?? data.endIndex
            print("SMSHOT \(name) \(index)/\(count) \(data[start..<end])")
            start = end
        }
    }

    private func dumpNodes(_ name: String, _ mounted: MountedTree) {
        print("SMNODE \(name) window=\(mounted.window.bounds) sheet=\(top(mounted.window).view.frame)")
        for node in mounted.nodes() where (node.identifier ?? "").hasPrefix("build23.sender.") {
            print("SMNODE \(name) \(node.identifier ?? "") \"\(node.label ?? "")\" \(node.traits.contains(.notEnabled) ? "disabled" : "enabled") \(node.frame)")
        }
    }

    /// The scroll views that scroll vertically, largest first.
    private func verticalScrollViews(in view: UIView) -> [UIScrollView] {
        var found: [UIScrollView] = []
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled, scroll.contentSize.height > scroll.bounds.height + 1 {
                found.append(scroll)
            }
            view.subviews.forEach(walk)
        }
        walk(view)
        return found.sorted { $0.bounds.width * $0.bounds.height > $1.bounds.width * $1.bounds.height }
    }
}

@MainActor
private func chain(_ window: UIWindow) -> [UIViewController] {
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
    chain(window).last ?? UIViewController()
}

/// A plain screen behind, with the sheet presented over it once it appears, as the app presents Share Margins.
private struct SheetHost<Sheet: View>: View {
    @ViewBuilder let sheet: () -> Sheet
    @State private var shown = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Now Playing (behind the sheet)").font(.title)
            Spacer()
        }
        .padding(.top, 80)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        .sheet(isPresented: $shown) { sheet() }
        .onAppear { shown = true }
    }
}
