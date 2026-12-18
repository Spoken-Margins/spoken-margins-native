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
        view.hidesTabs = false
    }

    @MainActor
    final class CurtainView: UIView {
        var hidesTabs = false {
            didSet { if hidesTabs != oldValue { scheduleApply() } }
        }
        private var hidden: [Weak] = []
        private var applyScheduled = false

        private struct Weak { weak var view: UIView? }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            scheduleApply()
        }

        /// The tab controller can join the window a moment after this view does, so the apply runs on the next turn.
        private func scheduleApply() {
            guard !applyScheduled else { return }
            applyScheduled = true
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyScheduled = false
                self.apply()
            }
        }

        private func apply() {
            let wanted = hidesTabs && window != nil
            let tabs = wanted ? Self.tabControllerViews(in: window) : []
            // Put back what was hidden and is no longer wanted hidden.
            for entry in hidden {
                guard let view = entry.view, !tabs.contains(where: { $0 === view }) else { continue }
                view.accessibilityElementsHidden = false
            }
            var newlyHidden = false
            for view in tabs where !view.accessibilityElementsHidden {
                view.accessibilityElementsHidden = true
                newlyHidden = true
            }
            hidden = tabs.map { Weak(view: $0) }
            // VoiceOver's cursor may sit on the Library: move it to what is on screen now.
            if newlyHidden { UIAccessibility.post(notification: .screenChanged, argument: nil) }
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
                view.subviews.forEach(walk)
            }
            walk(rootView)
            return found
        }
    }
}
