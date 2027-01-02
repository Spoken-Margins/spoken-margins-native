import SessionKitSharing
import UIKit

/// Whose the unnamed Margins in an opened backup are (#7233). The web's backup leaves the listener's own Margins unsigned,
/// but any `.zip` can hold unsigned packets, and one a stranger sent must not pass as the listener's own. So they are
/// added as theirs only when the listener says so, as the web asks before it restores one (#4226).
///
/// A backup can be opened from Files or AirDrop over any screen, a sheet included, so the question goes on whatever is on
/// top. If that screen is closed and takes the question with it, it is asked again: nothing waits on an answer that can no
/// longer be given.
@MainActor
enum MarginsBackupOwnerAsk {
    static func ask() async -> MarginsBackupOwner {
        var answer: MarginsBackupOwner?
        var shown: UIAlertController?
        var missedLooks = 0
        while answer == nil, !Task.isCancelled {
            missedLooks = shown?.presentingViewController == nil ? missedLooks + 1 : 0
            // Two looks in a row: a button's answer arrives just after its alert has gone.
            if missedLooks >= 2, let presenter = topPresenter() {
                let alert = UIAlertController(
                    title: "Are these your Margins?",
                    message: "This backup has Margins with no name on them. Add them as yours only if you made the backup.",
                    preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Add as Mine", style: .default) { _ in answer = .mine })
                alert.addAction(UIAlertAction(title: "Add as a Friend’s", style: .default) { _ in answer = .friends })
                alert.addAction(UIAlertAction(title: "Don’t Add", style: .cancel) { _ in answer = .leaveOut })
                presenter.present(alert, animated: true)
                shown = alert
                missedLooks = 0
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return answer ?? .leaveOut
    }

    /// The screen in front, or nil while there is none to ask on yet (a launch) or one is on its way in or out.
    private static func topPresenter() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = scenes.first { $0.activationState == .foregroundActive }?.keyWindow?.rootViewController
        while let next = top?.presentedViewController { top = next }
        guard let top, !(top is UIAlertController), !top.isBeingPresented, !top.isBeingDismissed else { return nil }
        return top
    }
}
