#if canImport(UIKit)
import SessionKit
import UIKit

/// Hands a file (the listening-signals log, #483, or the diagnostics export, #903) to the iOS share sheet.
/// Nothing is uploaded by the app.
///
/// The sheet is presented straight from UIKit, not as a SwiftUI `.sheet` inside the Settings form. Settings reads the
/// whole `Gate1AppModel`, which publishes many times a second while audio renders, and with the sheet hosted there the
/// share sheet kept reloading: its preview flipped between a thumbnail and the plain file icon and the People row
/// blanked and refilled (#4026). A sheet UIKit presents is outside every SwiftUI redraw.
@MainActor
enum ShareFilePresenter {
    /// Presents the share sheet for `fileURL` over whatever is on top. Does nothing without a foreground window.
    static func present(fileURL: URL) {
        guard let top = topViewController() else { return }
        top.present(makeController(fileURL: fileURL, anchoredIn: top.view), animated: true)
    }

    /// The sheet itself, apart from presenting it, so a test can check what it carries and how it is anchored.
    static func makeController(fileURL: URL, anchoredIn view: UIView) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: activityItems(for: fileURL), applicationActivities: nil)
        anchor(controller.popoverPresentationController, in: view)
        return controller
    }

    /// On iPad the sheet is a popover and crashes without an anchor; a centred one with no arrow reads like the phone's
    /// sheet. Apart from `makeController` so a test can give it a popover on any device (an iPhone has none to find).
    static func anchor(_ popover: UIPopoverPresentationController?, in view: UIView) {
        guard let popover else { return }
        popover.sourceView = view
        popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
        popover.permittedArrowDirections = []
    }

    /// What the sheet carries: the file. A test reads this; `UIActivityViewController` doesn't give its items back.
    static func activityItems(for fileURL: URL) -> [Any] { [fileURL] }

    /// The view controller a new sheet should go over: the front-most one, following presented sheets.
    static func topViewController() -> UIViewController? {
        topViewController(from: keyWindowRoot())
    }

    /// Something UIKit has presented over the root: a sheet, an alert, a dialog, a cover or the play queue, including
    /// one still being dismissed. SwiftUI doesn't observe these, so the Watch card (#4563) asks UIKit before it opens.
    static func rootHasPresentation() -> Bool {
        rootHasPresentation(from: keyWindowRoot())
    }

    /// The same question for the window in front: the one that is key across every scene (`FrontWindow`), so with two
    /// windows side by side on an iPad it is the one the listener is using, not whichever scene is listed first (#5402).
    static func frontWindowHasPresentation() -> Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.map { scene in
            FrontWindow.Scene(
                isForegroundActive: scene.activationState == .foregroundActive,
                windows: scene.windows.map { FrontWindow.Window(isKey: $0.isKeyWindow, root: $0.rootViewController) })
        }
        return rootHasPresentation(from: FrontWindow.root(of: scenes))
    }

    static func rootHasPresentation(from root: UIViewController?) -> Bool {
        root?.presentedViewController != nil
    }

    private static func keyWindowRoot() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        return window?.rootViewController
    }

    static func topViewController(from root: UIViewController?) -> UIViewController? {
        var top = root
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }
}
#endif
