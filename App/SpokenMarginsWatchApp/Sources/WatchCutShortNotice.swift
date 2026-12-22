import Foundation
import UserNotifications
import WatchKit

/// The Watch's word to a listener whose spoken Margin was cut short by a call, Siri or the system (#6434): three short
/// taps on the wrist and a local notification, "Margin cut short", whose tap opens the app and records again, aimed
/// where the cut Margin was. The words and the rules are `WatchRecordingCut`'s, host-tested in SessionKit.
///
/// The notification asks for provisional permission, which shows no prompt: it goes quietly to Notification Center
/// unless the listener has let the app's notifications through. The taps and the line under Record are what tell a
/// listener who said no.
@MainActor
enum WatchCutShortNotice {
    /// A notification tap's target, kept until Home is on screen to record it. Read once.
    private static var recordAgainTarget: (target: WatchRecordingTarget, cutAt: Date)?
    /// When the last cut was posted, so a tap long after it doesn't start a recording out of nowhere.
    private static var lastCutAt: Date?
    private static let delegate = Delegate()

    /// Set the delegate at launch, before a notification tap that launched the app is delivered.
    static func install() {
        UNUserNotificationCenter.current().delegate = delegate
    }

    /// Called when a recording starts, in front: provisional permission, never a prompt.
    static func prepare() {
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .provisional])
        }
    }

    /// The take was closed and kept: tap the wrist three times and post the notification.
    static func cutShort(target: WatchRecordingTarget) {
        let device = WKInterfaceDevice.current()
        Task {
            for tap in 0..<3 {
                if tap > 0 { try? await Task.sleep(for: .milliseconds(200)) }
                device.play(.click)
            }
        }
        let now = Date()
        lastCutAt = now
        let content = UNMutableNotificationContent()
        content.title = WatchRecordingCut.notificationTitle
        content.body = WatchRecordingCut.notificationBody
        content.userInfo = [
            WatchRecordingCut.targetKey: WatchRecordingCut.userInfoValue(target),
            cutAtKey: now.timeIntervalSince1970
        ]
        let request = UNNotificationRequest(identifier: WatchRecordingCut.notificationId, content: content, trigger: nil)
        Task {
            do { try await UNUserNotificationCenter.current().add(request) } catch {
                WatchDiagnostics.failed("cutShortNotificationFailed", error: error)
            }
        }
    }

    /// The app is in front: the line under Record says it now, so the notification goes.
    static func clearDelivered() {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [WatchRecordingCut.notificationId])
        center.removePendingNotificationRequests(withIdentifiers: [WatchRecordingCut.notificationId])
    }

    /// The tap's target, once: Home records it.
    /// Checked again here, not only at the tap: a target left unread must not start a recording much later.
    static func takeRecordAgainTarget() -> WatchRecordingTarget? {
        defer { recordAgainTarget = nil }
        guard let pending = recordAgainTarget, WatchRecordingCut.resumes(cutAt: pending.cutAt, tappedAt: Date()) else { return nil }
        return pending.target
    }

    nonisolated fileprivate static let cutAtKey = "cutAt"
    nonisolated fileprivate static let recordAgainRequested = Notification.Name("WatchCutShortRecordAgain")

    fileprivate static func tapped(target: WatchRecordingTarget?, cutAt: Date?) {
        let at = cutAt ?? lastCutAt
        guard let target, let at, WatchRecordingCut.resumes(cutAt: at, tappedAt: Date()) else { return }
        recordAgainTarget = (target, at)
        NotificationCenter.default.post(name: recordAgainRequested, object: nil)
    }

    /// Posted on the main actor when a notification tap asks Home to record again.
    nonisolated static var recordAgainRequestedName: Notification.Name { recordAgainRequested }

    /// Called by the notification centre on its own queue: so nonisolated, reading what it needs before it hops to the
    /// main actor (#2964, #6524).
    private final class Delegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
        /// The completion-handler form, its handler called on the main queue: the async form lets the system's own
        /// handler run off the main thread, which UserNotifications asserts against on iOS.
        nonisolated func userNotificationCenter(
            _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
            withCompletionHandler completionHandler: @escaping () -> Void
        ) {
            let info = response.notification.request.content.userInfo
            let isOurs = response.notification.request.identifier == WatchRecordingCut.notificationId
                && response.actionIdentifier == UNNotificationDefaultActionIdentifier
            let target = isOurs ? WatchRecordingCut.target(userInfoValue: info[WatchRecordingCut.targetKey]) : nil
            let cutAt = (info[WatchCutShortNotice.cutAtKey] as? Double).map(Date.init(timeIntervalSince1970:))
            nonisolated(unsafe) let done = completionHandler
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if isOurs { WatchCutShortNotice.tapped(target: target, cutAt: cutAt) }
                }
                done()
            }
        }

        /// In front, the line under Record already says it: no banner over the screen.
        nonisolated func userNotificationCenter(
            _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
        ) {
            nonisolated(unsafe) let done = completionHandler
            DispatchQueue.main.async { done([]) }
        }
    }
}
