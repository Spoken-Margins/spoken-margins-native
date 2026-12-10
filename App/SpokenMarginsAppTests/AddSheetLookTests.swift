import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// Throwaway look for #5876, never merged: draws the Add sheet with its paste-or-type bar on an SE at default size and
/// accessibility5 (scrolled to the end too), the bar typed and failed, the friend's-source sheet, and the Library card
/// idle and busy. Each shot is printed as base64 JPEG chunks (`SMSHOT`) into the xcodebuild log; frames as `SMNODE`.
@MainActor
final class AddSheetLookTests: XCTestCase {
    func testLookAtTheAddSheetAndTheCard() async throws {
        for (sizeName, size) in [("default", DynamicTypeSize.large), ("ax3", .accessibility3), ("ax5", .accessibility5)] {
            let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
            try await shoot("sheet-se-\(sizeName)", size: size) {
                ExperienceAddSourceFlow(initialRoute: .importFromFiles).environmentObject(model)
            } after: { window in
                guard let scroll = Self.scrollViews(in: window).max(by: { $0.contentSize.height < $1.contentSize.height }) else {
                    print("SMNODE sheet-se-\(sizeName) no scroll view"); return
                }
                let maxY = max(0, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
                print("SMNODE sheet-se-\(sizeName) content=\(scroll.contentSize.height) insetBottom=\(scroll.adjustedContentInset.bottom) "
                      + "bounds=\(scroll.bounds.height) endOffset=\(maxY)")
                scroll.setContentOffset(CGPoint(x: 0, y: maxY - scroll.adjustedContentInset.top), animated: false)
            }
            if size != .large { try await shootAgain("sheet-se-\(sizeName)-end") }
        }
        // The bar with a typed link (Paste became Add), and after a failed link.
        let typed = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        try await shoot("sheet-se-typed", size: .large) {
            ExperienceAddSourceFlow(initialRoute: .importFromFiles).environmentObject(typed)
        } after: { _ in typed.sourceLinkURL = "https://example.com/a-long-article-about-birds" }
        try await shootAgain("sheet-se-typed")
        let failed = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        try await shoot("sheet-se-failed", size: .large) {
            ExperienceAddSourceFlow(initialRoute: .importFromFiles).environmentObject(failed)
        } after: { _ in
            failed.sourceLinkURL = "https://example.com/blocked"
            failed.sourceLinkImportState = "failure"
            failed.sourceLinkImportMessage = "Couldn't read that page (HTTP 403)."
        }
        try await shootAgain("sheet-se-failed")
        // The friend's-source sheet opens the same sheet on the route the friend's item asks for.
        let friend = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
        try await shoot("friend-source-se-default", size: .large, dark: true) {
            ExperienceAddSourceFlow(initialRoute: .linkOrPodcast).environmentObject(friend)
        }
        // The Library card: idle on a copied link, then busy after Paste.
        UIPasteboard.general.url = URL(string: "https://en.wikipedia.org/wiki/Bird")
        for (sizeName, size) in [("default", DynamicTypeSize.large), ("ax5", .accessibility5)] {
            let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
            let clipboard = ClipboardLinkOfferModel(defaults: UserDefaults(suiteName: "look-5876-\(sizeName)")!)
            await clipboard.refresh()
            print("SMNODE card-\(sizeName) offered=\(clipboard.showsCard)")
            try await shoot("card-se-\(sizeName)", size: size, height: 260) {
                VStack { ClipboardLinkOfferCard(clipboard: clipboard).padding(16); Spacer() }.environmentObject(model)
            }
            clipboard.beganAdding()
            clipboard.markHandled()
            print("SMNODE card-\(sizeName) busyAfterMarkHandled=\(clipboard.showsCard)")
            try await shootAgain("card-se-\(sizeName)-busy")
        }
    }

    /// The Library card alone (its own test, so the sheet's shots don't use up the 2-minute allowance), idle on a
    /// copied link at default size and accessibility5, then busy after its Paste began.
    func testLookAtTheCard() async throws {
        UIPasteboard.general.url = URL(string: "https://en.wikipedia.org/wiki/Bird")
        for (sizeName, size) in [("default", DynamicTypeSize.large), ("ax5", .accessibility5)] {
            let model = Gate1AppModel(audioPlaybackClient: NoopAudioPlaybackClient())
            let clipboard = ClipboardLinkOfferModel(defaults: UserDefaults(suiteName: "look-5876-card-\(sizeName)")!)
            await clipboard.refresh()
            print("SMNODE card-\(sizeName) offered=\(clipboard.showsCard)")
            fflush(stdout)
            try await shoot("card-se-\(sizeName)", size: size, height: 300) {
                VStack { ClipboardLinkOfferCard(clipboard: clipboard).padding(16); Spacer() }.environmentObject(model)
            }
            fflush(stdout)
            clipboard.beganAdding()
            clipboard.markHandled()
            print("SMNODE card-\(sizeName) busyAfterMarkHandled=\(clipboard.showsCard)")
            try await shootAgain("card-se-\(sizeName)-busy")
            fflush(stdout)
        }
    }

    private var window: UIWindow?

    private func shoot<V: View>(
        _ name: String, size: DynamicTypeSize, height: CGFloat = 667, dark: Bool = false, @ViewBuilder _ content: () -> V,
        after: ((UIWindow) -> Void)? = nil
    ) async throws {
        window?.isHidden = true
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
        if let after {
            after(window)
            try await Task.sleep(nanoseconds: 800_000_000)
        }
    }

    private func shootAgain(_ name: String) async throws {
        let window = try XCTUnwrap(window)
        try await Task.sleep(nanoseconds: 600_000_000)
        capture(name, window)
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
