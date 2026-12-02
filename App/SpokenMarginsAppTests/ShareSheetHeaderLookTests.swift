@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway, never merged (#5314): draws the Share Margins sheet with eight Margins, opened and scrolled to the end of
/// its list, upright at the default size, AX3 and AX5, sideways at the default size, and the reply sheet once, into the
/// test log as PNGs, so a session that may not boot a simulator can look at it. Each picture is printed as base64 lines
/// `SMSHOT <name> <i>/<n> <data>`, with `SMNODE` lines giving the frames of the heading, Cancel and the list's top.
@MainActor
final class ShareSheetHeaderLookTests: XCTestCase {
    private struct Case {
        let name: String
        let size: UIContentSizeCategory
        let sideways: Bool
        let reply: Bool
    }

    private static let cases: [Case] = [
        Case(name: "default", size: .large, sideways: false, reply: false),
        Case(name: "ax3", size: .accessibilityExtraLarge, sideways: false, reply: false),
        Case(name: "ax5", size: .accessibilityExtraExtraExtraLarge, sideways: false, reply: false),
        Case(name: "sideways", size: .large, sideways: true, reply: false),
        Case(name: "reply", size: .large, sideways: false, reply: true),
    ]

    func testHeaderLook() async throws {
        let was = AccessibilityAutomation.enable()
        defer { if let was { AccessibilityAutomation.set(was) } }
        for look in Self.cases {
            let model = try makeModel()
            if look.reply {
                model.sharingState.replyBackTitle = "Share replies with Ana"
                model.sharingState.replyBackCaption = "These arrive marked new, so Ana can hear just them."
            }
            model.isSharingInterjectionsPresented = true
            let coordinator = Build23SharingCoordinator(model: model)
            let view = SheetHost {
                Build23SenderSharingHost(coordinator: coordinator)
                    .environmentObject(model)
            }
            let mounted = try mount(AnyView(view), size: look.size, sideways: look.sideways)
            defer { mounted.close() }
            let name = look.name
            _ = try await mounted.waitForNode("\(name) cancel") { $0.identifier == "build23.sender.cancel" }
            for margin in coordinator.snapshot.margins {
                coordinator.send(.setIncluded(id: margin.id, included: true))
            }
            try await settle(mounted.window)
            print("SMNODE \(name) stage=\(coordinator.snapshot.stage) reply=\(coordinator.snapshot.isReplyBack)")
            dumpNodes("\(name)-open", mounted)
            shot("\(name)-a-open", mounted.window)
            guard let scroll = verticalScrollViews(in: top(mounted.window).view).first else {
                print("SMNODE \(name) no scroll view")
                continue
            }
            let end = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            scroll.setContentOffset(CGPoint(x: 0, y: end), animated: false)
            try await settle(mounted.window)
            let listTop = scroll.convert(CGPoint(x: 0, y: scroll.contentOffset.y + scroll.adjustedContentInset.top), to: nil).y
            print("SMNODE \(name) end offset=\(scroll.contentOffset.y) listTop=\(listTop) insets=\(scroll.adjustedContentInset)")
            dumpNodes("\(name)-end", mounted)
            shot("\(name)-b-end", mounted.window)
            let pressed = mounted.press { $0.identifier == "build23.sender.cancel" }
            try? await pollUntil(timeout: .seconds(5)) { !model.isSharingInterjectionsPresented }
            print("SMNODE \(name) cancel pressed=\(pressed) closed=\(!model.isSharingInterjectionsPresented)")
        }
    }

    // MARK: - Fixtures

    private func makeModel() throws -> Gate1AppModel {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient(), databaseURLOverride: root.appending(path: "library.sqlite"))
        model.resetAndSeed()
        let itemID = model.selectedItem.id
        let long = "This is the part where the argument turns, and I think it is worth hearing twice. "
            + "The evidence here is one study, and a small one, so I would hold it loosely, but the way the author "
            + "builds from it to the conclusion is the interesting move, and I want you to hear the next minute with that in mind."
        let short = ["Good point.", "I disagree a little.", "Listen to this bit.", "Worth a second listen.",
                     "Same as I thought.", "Hold that thought.", "This is the key line."]
        let words = [long] + short
        model.selectedItem.interjections = words.enumerated().map { index, transcript in
            Interjection(
                id: "margin-look-\(index)", itemId: itemID, sessionId: "session-look", targetType: .item, targetId: itemID,
                createdAt: Date(timeIntervalSince1970: TimeInterval(index + 1)), roughPercent: (index + 1) * 10,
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
        window.overrideUserInterfaceStyle = .light
        window.traitOverrides.preferredContentSizeCategory = size
        if sideways { window.traitOverrides.verticalSizeClass = .compact }
        let root = view
            .environment(\.dynamicTypeSize, DynamicTypeSize(size) ?? .large)
            .environment(\.verticalSizeClass, sideways ? .compact : .regular)
        window.rootViewController = UIHostingController(rootView: root)
        window.makeKeyAndVisible()
        return MountedTree(window: window, previousKeyWindow: previousKeyWindow)
    }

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
        for node in mounted.nodes() where ["build23.sender.heading", "build23.sender.cancel", "build23.sender.export",
                                           "build23.sender.caption", "build23.sender.review.share"].contains(node.identifier ?? "") {
            print("SMNODE \(name) \(node.identifier ?? "") \"\(node.label ?? "")\" \(node.frame)")
        }
    }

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
