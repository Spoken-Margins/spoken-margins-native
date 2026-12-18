#if canImport(UIKit)
import SessionKit
#if canImport(UIKit)
import UIKit
#endif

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
        present(items: activityItems(for: fileURL), completion: {})
    }

    /// Presents one share sheet for `items`, in that order, and calls `completion` when the sheet closes, whether it
    /// shared or was cancelled. Your AI's "Share with Your AI" hands it the prompt and, when the listener chose it, the
    /// listening signals file (#5472, Design 2a). Calls `completion` at once without a foreground window.
    static func present(items: [Any], completion: @escaping () -> Void) {
        present(items: items) { (_: Bool) in completion() }
    }

    /// The same, telling `completion` whether the listener finished sharing (true) or cancelled (false). Send my listening
    /// (#4050) waits for a reply only after a finished share. False at once without a foreground window.
    static func present(items: [Any], completion: @escaping (_ completed: Bool) -> Void) {
        guard let top = topViewController() else { return completion(false) }
        let controller = makeController(items: items, anchoredIn: top.view)
        controller.completionWithItemsHandler = { _, completed, _, _ in completion(completed) }
        top.present(controller, animated: true)
    }

    /// The same, telling `completion` which activity the listener picked (iOS gives an extension's bundle identifier) and
    /// whether it finished. "Save pages from Safari" (#5837) reads it to tell a save to Spoken Margins from a cancel.
    /// `anchor` is the view behind the button: on an iPad the popover points at it (#5837 Design). UIKit places it
    /// from the view itself, so no coordinate space is converted.
    static func presentReportingActivity(items: [Any], anchor: UIView? = nil,
                                         completion: @escaping (_ activityType: String?, _ completed: Bool) -> Void) {
        guard let top = topViewController() else { return completion(nil, false) }
        let controller = makeController(items: items, anchoredIn: top.view)
        if let popover = controller.popoverPresentationController, let anchor, anchor.window != nil {
            popover.sourceView = anchor
            popover.sourceRect = anchor.bounds
            popover.permittedArrowDirections = .any
        }
        controller.completionWithItemsHandler = { activityType, completed, _, _ in completion(activityType?.rawValue, completed) }
        top.present(controller, animated: true)
    }

    /// The sheet itself, apart from presenting it, so a test can check what it carries and how it is anchored.
    static func makeController(fileURL: URL, anchoredIn view: UIView) -> UIActivityViewController {
        makeController(items: activityItems(for: fileURL), anchoredIn: view)
    }

    static func makeController(items: [Any], anchoredIn view: UIView) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        anchor(controller.popoverPresentationController, in: view)
        return controller
    }

    /// What Your AI's share sheet carries: the prompt first, then the signals file when there is one.
    static func yourAIItems(prompt: String, signalsFileURL: URL?) -> [Any] {
        var items: [Any] = [prompt]
        if let signalsFileURL { items.append(signalsFileURL) }
        return items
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
