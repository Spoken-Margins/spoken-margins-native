import SessionKit
import Speech

/// Whether the listener has Speech Recognition turned off for the app (#268).
/// Read at display time, so a Margin's status follows the setting when it changes.
enum SpeechRecognitionAccess {
    /// Whether this Margin waits on the listener's answer to the Speech Recognition ask. Lives here, not on
    /// `SpeechAskController`, so a row's plain values can be built without the controller and the app model it reaches.
    nonisolated static func marginIsWaitingForAnswer(
        _ marginIdentity: String,
        defaults: UserDefaults = .standard,
        access: SpeechRecognitionAccessState = SpeechRecognitionAccess.state
    ) -> Bool {
        SpeechAskWaitingList(stored: defaults.stringArray(forKey: SpeechAskWaitingList.storageKey))
            .isWaiting(marginIdentity, access: access)
    }

    /// Where the status comes from. Tests replace it; the app never does.
    nonisolated(unsafe) static var statusProvider: () -> SFSpeechRecognizerAuthorizationStatus = {
        SFSpeechRecognizer.authorizationStatus()
    }

    static var isOff: Bool {
        switch statusProvider() {
        case .denied, .restricted: true
        default: false
        }
    }

    /// Already allowed, with no question to ask. Background work that must not interrupt the listener checks this
    /// instead of calling the transcriber, whose own authorization step shows iOS's prompt when the answer is still
    /// open (#2966: the "Just heard" peek runs while the microphone is live).
    static var isAuthorized: Bool { statusProvider() == .authorized }

    /// The same answer in SessionKit's words, so the rule for listening for the end phrase can be tested on the host
    /// (#3940). Reading it never asks.
    static var state: SpeechRecognitionAccessState {
        switch statusProvider() {
        case .authorized: .authorized
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
    }
}
