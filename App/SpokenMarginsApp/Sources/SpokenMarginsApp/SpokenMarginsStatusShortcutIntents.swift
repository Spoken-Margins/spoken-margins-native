#if !SPOKEN_MARGINS_LEGACY
import AppIntents
import Foundation
import SessionKit

/// Three Shortcuts actions that answer true or false, so a listener's own Shortcut (a screenshot automation, Back Tap,
/// the Action button) branches with an If and goes on only while Spoken Margins is busy (#6388). Each runs without
/// opening the app, shows nothing and says nothing, so an automation stays silent. They only read: nothing is started,
/// paused or resumed. When iOS has to start the app to answer, it answers from what the launch restored, which plays
/// nothing. The rules are `ShortcutStatusQuery`'s, tested on the host.
@MainActor
enum SpokenMarginsStatusShortcutAction {
    /// Asks the player too, not only the app's status, which can say "playing" over silence.
    static func isPlaying(_ model: Gate1AppModel?) async throws -> Bool {
        guard let model else { return false }
        return try await ShortcutStatusQuery.isPlaying(
            read: {
                .init(
                    status: model.snapshot.status, hasSession: model.hasActiveSession,
                    transport: model.engine?.currentPlaybackTransportState()
                )
            },
            wait: { try await Task.sleep(for: .milliseconds(200)) }
        )
    }

    static func isLiveSessionRunning(files: LiveSessionFileWorker = .shared) async -> Bool {
        ShortcutStatusQuery.isLiveSessionRunning(await files.runningSession())
    }
}

struct IsSpokenMarginsPlayingIntent: AppIntent {
    static let title: LocalizedStringResource = "Is Spoken Margins Playing?"
    static let description = IntentDescription(
        "Returns true when Spoken Margins is playing something now. Paused, finished, or nothing open returns false. A live session alone is not playing: use Is a Live Session Running? for that. Use it in an If so a shortcut only goes on while you listen. Asked by voice, playback may pause first, so it works best from an automation, Back Tap or the Action button. It doesn't open the app and changes nothing."
    )
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        .result(value: try await SpokenMarginsStatusShortcutAction.isPlaying(ListeningEditionShortcutBridge.settledModel()))
    }
}

struct IsLiveSessionRunningIntent: AppIntent {
    static let title: LocalizedStringResource = "Is a Live Session Running?"
    static let description = IntentDescription(
        "Returns true when a live session is running in Spoken Margins: the one Add Margin and Add Voice Margin would add to. Use it in an If so a shortcut only goes on during a live session. It doesn't open the app and changes nothing."
    )
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        .result(value: await SpokenMarginsStatusShortcutAction.isLiveSessionRunning())
    }
}

struct IsCallOnIntent: AppIntent {
    static let title: LocalizedStringResource = "Is a Call On?"
    static let description = IntentDescription(
        "Returns true while a phone call or an app call (FaceTime, Teams and the like) is going on. A call holds the microphone even when muted, so a shortcut can skip recording then. It doesn't open the app and changes nothing."
    )
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<Bool> {
        .result(value: LiveSessionSpokenMargins.isOnACall)
    }
}
#endif
