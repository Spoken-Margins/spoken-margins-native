import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway look for #5754, never merged: draws the Add sheet on an SE at default size, accessibility3 and accessibility5,
/// at the top and scrolled to the true end, plus the friend's-source sheet at accessibility5. Each shot is printed as
/// base64 JPEG chunks (`SMSHOT`) into the xcodebuild log; geometry as `SMNODE`.
@MainActor
final class AddSheetAXLookTests: XCTestCase {
    func testLookDefault() async throws {
        try await look("default", size: .large, scrollToEnd: false)
    }

    func testLookAX3() async throws {
        try await look("ax3", size: .accessibility3)
    }

    func testLookAX5() async throws {
        try await look("ax5", size: .accessibility5)
    }

    func testLookAX5Dark() async throws {
        try await look("ax5-dark", size: .accessibility5, dark: true)
    }

    func testLookAX5FriendSource() async throws {
        try await look("friend-ax5", size: .accessibility5, route: .linkOrPodcast, searchPodcasts: false)
    }

    private func look(_ name: String, size: DynamicTypeSize, route: AddSourceRoute = .importFromFiles,
                      searchPodcasts: Bool = true, dark: Bool = false, scrollToEnd: Bool = true) async throws {
        let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        let window = try await shoot("sheet-se-\(name)", size: size, dark: dark) {
            ExperienceAddSourceFlow(initialRoute: route, onSearchPodcasts: searchPodcasts ? {} : nil).environmentObject(model)
        }
        report("sheet-se-\(name)", window)
        guard scrollToEnd, let scroll = Self.scrollViews(in: window).max(by: { $0.contentSize.height < $1.contentSize.height })
        else { return }
        for _ in 0..<6 {
            let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            scroll.setContentOffset(CGPoint(x: 0, y: max(-scroll.adjustedContentInset.top, end)), animated: false)
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        capture("sheet-se-\(name)-end", window)
        report("sheet-se-\(name)-end", window)
    }

    private func report(_ name: String, _ window: UIWindow) {
        if let scroll = Self.scrollViews(in: window).max(by: { $0.contentSize.height < $1.contentSize.height }) {
            print("SMNODE \(name) content=\(scroll.contentSize.height) insetTop=\(scroll.adjustedContentInset.top) "
                  + "insetBottom=\(scroll.adjustedContentInset.bottom) bounds=\(scroll.bounds.height) offset=\(scroll.contentOffset.y)")
        }
        let tree = MountedTree(window: window, previousKeyWindow: nil)
        for node in tree.nodes() where (node.identifier ?? "").hasPrefix("addSource.") || node.identifier == "sourceLink.url.field"
            || node.label == "Paste" {
            print("SMNODE \(name) \(node.identifier ?? "-") label=\(node.label ?? "-") frame=\(node.frame)")
        }
        fflush(stdout)
    }

    private var window: UIWindow?

    private func shoot<V: View>(
        _ name: String, size: DynamicTypeSize, height: CGFloat = 667, dark: Bool = false, @ViewBuilder _ content: () -> V
    ) async throws -> UIWindow {
        window?.isHidden = true
        _ = AccessibilityAutomation.enable()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 375, height: height)
        window.traitOverrides.preferredContentSizeCategory = UIContentSizeCategory(size)
        let root = content()
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, dark ? .dark : .light)
        window.rootViewController = UIHostingController(rootView: root)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        window.isHidden = false
        self.window = window
        try await Task.sleep(nanoseconds: 1_500_000_000)
        capture(name, window)
        return window
    }

    private func capture(_ name: String, _ window: UIWindow) {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let base64 = image.jpegData(compressionQuality: 0.85)?.base64EncodedString() else { return }
        let chunks = stride(from: 0, to: base64.count, by: 8_000).map { start -> String in
            let from = base64.index(base64.startIndex, offsetBy: start)
            let to = base64.index(from, offsetBy: min(8_000, base64.count - start))
            return String(base64[from..<to])
        }
        for (index, chunk) in chunks.enumerated() {
            print("SMSHOT \(name) \(index + 1)/\(chunks.count) \(chunk)")
        }
        fflush(stdout)
    }

    private static func scrollViews(in view: UIView) -> [UIScrollView] {
        ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollViews(in: $0) }
    }
}

private extension UIContentSizeCategory {
    init(_ size: DynamicTypeSize) {
        switch size {
        case .accessibility3: self = .accessibilityExtraLarge
        case .accessibility5: self = .accessibilityExtraExtraExtraLarge
        default: self = .large
        }
    }
}
