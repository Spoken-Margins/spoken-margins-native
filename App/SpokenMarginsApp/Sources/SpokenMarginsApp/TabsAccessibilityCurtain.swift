import SwiftUI
import UIKit

/// #5695: hides the app's tab view (the Library, the other tabs and the tab bar) from VoiceOver while a full-screen
/// overlay such as the first-run pick is up.
///
/// SwiftUI's `.accessibilityHidden` stops at the tab view: a `.sidebarAdaptable` `TabView` is a UIKit tab controller,
/// and each tab's screen is hosted in its own controller, so the flag on the root never reached them. The Test Desk's
/// tree read of the real app (#5695, 2026-12-18) still listed the Library heading, its rows and the tab bar behind the
/// pick after the SwiftUI-only fix. UIKit's `accessibilityElementsHidden` on the tab controller's view hides that whole
/// subtree from VoiceOver and every other assistive client.
///
/// The curtain is a zero-size view in the same window. It finds the tab controllers' views under the window's root view
/// (never a presented controller's, so a sheet over the overlay stays readable), hides only those, and puts back exactly
/// the ones it hid.
struct TabsAccessibilityCurtain: UIViewRepresentable {
    var hidesTabs: Bool

    func makeUIView(context: Context) -> CurtainView {
        let view = CurtainView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: CurtainView, context: Context) {
        view.hidesTabs = hidesTabs
    }

    static func dismantleUIView(_ view: CurtainView, coordinator: ()) {
        view.tearDown()
    }

    @MainActor
    final class CurtainView: UIView {
        var hidesTabs = false {
            didSet {
                guard hidesTabs != oldValue else { return }
                if hidesTabs { startWatching() } else { restore(announce: true) }
            }
        }
        /// Only the views this curtain itself hid, so a flag someone else set is never cleared.
        private var hiddenByCurtain: [Weak] = []
        private var watch: Task<Void, Never>?

        private struct Weak { weak var view: UIView? }

        /// How often the curtain looks again while it is up: the tab controller can join the window after this view,
        /// or be rebuilt while the pick shows, and a new one must be hidden too.
        static let rescan: Duration = .milliseconds(500)

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { restore(announce: false) } else if hidesTabs { startWatching() }
        }

        /// Called by `dismantleUIView`: puts everything back at once, before SwiftUI lets go of this view.
        func tearDown() {
            restore(announce: false)
            hidesTabs = false
        }

        private func startWatching() {
            apply()
            guard watch == nil else { return }
            watch = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: Self.rescan)
                    guard let self, !Task.isCancelled, self.hidesTabs, self.window != nil else { return }
                    self.apply()
                }
            }
        }

        private func apply() {
            guard hidesTabs, window != nil else { return }
            hiddenByCurtain.removeAll { $0.view == nil }
            var newlyHidden = false
            for view in Self.tabControllerViews(in: window) where !view.accessibilityElementsHidden {
                view.accessibilityElementsHidden = true
                hiddenByCurtain.append(Weak(view: view))
                newlyHidden = true
            }
            // VoiceOver's cursor may sit on the Library: move it to what is on screen now.
            if newlyHidden { UIAccessibility.post(notification: .screenChanged, argument: nil) }
        }

        /// Synchronous, so a dismantled or detached curtain never leaves the Library hidden.
        private func restore(announce: Bool) {
            watch?.cancel()
            watch = nil
            let restored = hiddenByCurtain.compactMap(\.view)
            hiddenByCurtain = []
            restored.forEach { $0.accessibilityElementsHidden = false }
            if announce, !restored.isEmpty { UIAccessibility.post(notification: .screenChanged, argument: nil) }
        }

        /// The views of every `UITabBarController` under the window's root view, outermost first. Only the root view's
        /// subtree is searched, so presented controllers (sheets, covers), which UIKit puts beside it, are left out.
        /// The root's own view is never hidden: the overlay lives there.
        static func tabControllerViews(in window: UIWindow?) -> [UIView] {
            guard let rootView = window?.rootViewController?.view else { return [] }
            var found: [UIView] = []
            func walk(_ view: UIView) {
                if view !== rootView, view.next is UITabBarController {
                    found.append(view)
                    return
                }
                for child in view.subviews { walk(child) }
            }
            walk(rootView)
            return found
        }
    }
}
