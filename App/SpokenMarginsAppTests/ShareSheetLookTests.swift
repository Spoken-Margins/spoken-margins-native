@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#5335): draws the Share Margins list and preview at the branch's code, upright and sideways,
/// at the default size and AX5, light and dark, into the test log as PNGs, so a session that may not boot a simulator
/// can look at them. Each picture is printed as
/// base64 lines `SMSHOT <name> <i>/<n> <data>`, with `SMNODE` lines giving the frames of the controls.
@MainActor
final class ShareSheetLookTests: XCTestCase {
    private struct Config {
        let name: String
        let size: UIContentSizeCategory
        let dark: Bool
        let sideways: Bool
    }

    private static let configs: [Config] = [
        Config(name: "up-default-light", size: .large, dark: false, sideways: false),
        Config(name: "up-ax5-light", size: .accessibilityExtraExtraExtraLarge, dark: false, sideways: false),
        Config(name: "up-ax5-dark", size: .accessibilityExtraExtraExtraLarge, dark: true, sideways: false),
        Config(name: "side-default-light", size: .large, dark: false, sideways: true),
        Config(name: "side-ax5-dark", size: .accessibilityExtraExtraExtraLarge, dark: true, sideways: true),
    ]

    func testListSheet() async throws {
        try await look(reply: false)
    }

    private func look(reply: Bool) async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        let kind = reply ? "reply" : "list"
        for config in Self.configs {
            let sizeName = config.name
            let size = config.size
            let model = try makeModel()
            let coordinator = Build23SharingCoordinator(model: model)
            if reply {
                model.presentReplyBackShare(ReplyBackOffer(replies: model.selectedItem.interjections, others: [], friendLabels: ["Cole"]))
            }
            let view = SheetHost {
                Build23SenderSharingExperience(coordinator: coordinator)
                    .environmentObject(model)
            }
            let mounted = try mount(AnyView(view), size: size, dark: config.dark, sideways: config.sideways)
            defer { mounted.close() }
            let name = "\(kind)-\(sizeName)"

            _ = try await mounted.waitForNode("\(name) review") { $0.identifier == "build23.sender.review.share" }
            if !reply {
                for margin in coordinator.snapshot.margins {
                    coordinator.send(.setIncluded(id: margin.id, included: true))
                }
            }
            coordinator.send(.setPrivateSharingRightsConfirmed(true))
            print("SMNODE \(name) stage=\(coordinator.snapshot.stage) showsList=\(coordinator.snapshot.showsList)")
            try await settle(mounted.window)
            try await pollUntil(timeout: .seconds(10)) {
                mounted.nodes().contains { $0.identifier == "build23.sender.review.share.file" }
            }
            try await settle(mounted.window)
            try await shots("\(name)-1-review", mounted)

            coordinator.send(.buildRecipientPreview)
            try await waitForSharingPreview(coordinator)
            XCTAssertEqual(coordinator.snapshot.previewState, .ready, "\(name): the preview never got ready")
            _ = try await mounted.waitForNode("\(name) preview") { $0.identifier == "build23.sender.share.present" }
            try await settle(mounted.window)
            dumpNodes("\(name)-2-preview", mounted)
            shot("\(name)-2-preview-a-open", mounted.window)
        }
    }

    /// The screen as it opens, scrolled to the long Margin, then to the end.
    private func shots(_ name: String, _ mounted: MountedTree) async throws {
        dumpNodes(name, mounted)
        shot("\(name)-a-open", mounted.window)
        guard let scroll = verticalScrollViews(in: top(mounted.window).view).first else {
            return print("SMNODE \(name) no scroll view scrolls")
        }
        let window = scroll.bounds.height - scroll.adjustedContentInset.top - scroll.adjustedContentInset.bottom
        print("SMNODE \(name) scroll=\(scroll.convert(scroll.bounds, to: nil)) insets=\(scroll.adjustedContentInset) listWindow=\(window) sheet=\(top(mounted.window).view.frame.height)")
        if let long = mounted.nodes().first(where: { ($0.label ?? "").contains("Long Margin start") }) {
            let sheetTop = top(mounted.window).view.convert(CGPoint.zero, to: nil).y
            let offset = scroll.contentOffset.y + long.frame.minY - (sheetTop + 20)
            scroll.setContentOffset(CGPoint(x: 0, y: max(-scroll.adjustedContentInset.top, offset)), animated: false)
            try await settle(mounted.window)
            dumpNodes("\(name)-long", mounted)
            shot("\(name)-b-long", mounted.window)
        } else {
            print("SMNODE \(name) no long Margin node")
        }
        let bottom = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        try await settle(mounted.window)
        dumpNodes("\(name)-end", mounted)
        shot("\(name)-c-end", mounted.window)
    }

    // MARK: - Fixtures

    private func makeModel() throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let itemID = model.selectedItem.id
        let long = "Long Margin start. " + Array(repeating: "The host says music moves us because it plays with what we expect next, and I keep thinking about how that matches the way I listen to a podcast in the car.", count: 7).joined(separator: " ") + " Long Margin end."
        let words = [
            long,
            "This is the part where the argument turns.",
            "Worth hearing twice.",
            "One study, and a small one.",
            "Send this to Sam.",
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

    private func mount(_ view: AnyView, size: UIContentSizeCategory, dark: Bool, sideways: Bool) throws -> MountedTree {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let screen = scene.screen.bounds
        // Sideways is drawn as a landscape-sized window with a compact height; the simulator itself stays upright.
        window.frame = sideways ? CGRect(x: 0, y: 0, width: max(screen.width, screen.height), height: min(screen.width, screen.height)) : screen
        if sideways {
            window.traitOverrides.verticalSizeClass = .compact
        }
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.traitOverrides.preferredContentSizeCategory = size
        window.rootViewController = UIHostingController(rootView: view.environment(\.dynamicTypeSize, DynamicTypeSize(size) ?? .large))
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
            print("SMNODE \(name) \(node.identifier ?? "") \"\((node.label ?? "").prefix(60))\" \(node.frame)")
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
