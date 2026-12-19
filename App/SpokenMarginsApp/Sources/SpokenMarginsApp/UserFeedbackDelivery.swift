import SwiftUI
import SessionKit
#if canImport(UIKit)
import UIKit
#endif

/// The effects of delivering feedback, shared by every presentation of the same event.
/// Immutable environment injection lets mounted views use a controlled clock without global hooks.
struct UserFeedbackDeliveryEffects: Sendable {
    let announce: @MainActor @Sendable (String) -> Void
    let sleep: @Sendable (Duration) async throws -> Void
    /// Whether VoiceOver or Switch Control is running, so banners stay long enough to use them (#1927).
    var assistiveTechnologyRunning: @MainActor @Sendable () -> Bool = { false }
    /// Whether banners get twice their usual time: also Speak Screen, Speak Selection or AssistiveTouch (#6577).
    var longerTimers: @MainActor @Sendable () -> Bool = { false }

    static let live = Self(
        announce: { message in
            #if canImport(UIKit)
            UIAccessibility.post(notification: .announcement, argument: message)
            #endif
        },
        sleep: { duration in try await Task.sleep(for: duration) },
        assistiveTechnologyRunning: { AssistiveTechnology.isRunning },
        longerTimers: { AssistiveTechnology.needsLongerTimers }
    )
}

/// Whether VoiceOver or Switch Control is running. Timed cards and banners ask this one place, so none of them
/// forgets Switch Control (#1927, #3720). While it is, a banner with a button and the timed cards stay until closed.
@MainActor
enum AssistiveTechnology {
    static var isRunning: Bool {
        #if canImport(UIKit)
        UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
        #else
        false
        #endif
    }

    /// Whether banners and notes that go away on their own get twice their usual time: VoiceOver, Switch Control,
    /// Speak Screen, Speak Selection or AssistiveTouch is on (`AssistiveReadingSettings.needsLongerTimers`, #6577).
    static var needsLongerTimers: Bool { AssistiveReadingSettingsWatcher.shared.settings.needsLongerTimers }
}

/// The listener's assistive reading settings, read again whenever the system says one changed, so a setting turned on
/// or off while the app runs reaches the next banner, and a banner on screen redraws with it (#6577).
@MainActor
@Observable
final class AssistiveReadingSettingsWatcher {
    static let shared = AssistiveReadingSettingsWatcher()

    private(set) var settings = AssistiveReadingSettings()

    private init() {
        #if canImport(UIKit)
        settings = Self.current()
        let names = [
            UIAccessibility.voiceOverStatusDidChangeNotification,
            UIAccessibility.switchControlStatusDidChangeNotification,
            UIAccessibility.speakScreenStatusDidChangeNotification,
            UIAccessibility.speakSelectionStatusDidChangeNotification,
            UIAccessibility.assistiveTouchStatusDidChangeNotification,
        ]
        // The watcher lives as long as the app, and the observers hold it weakly, so they are never removed.
        for name in names {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.settings = Self.current() }
            }
        }
        #endif
    }

    #if canImport(UIKit)
    private static func current() -> AssistiveReadingSettings {
        AssistiveReadingSettings(
            voiceOver: UIAccessibility.isVoiceOverRunning,
            switchControl: UIAccessibility.isSwitchControlRunning,
            speakScreen: UIAccessibility.isSpeakScreenEnabled,
            speakSelection: UIAccessibility.isSpeakSelectionEnabled,
            assistiveTouch: UIAccessibility.isAssistiveTouchRunning
        )
    }
    #endif
}

/// Whether the listener is touching the banner or has VoiceOver or Switch Control focus on it. The
/// dismiss timer waits while it is (#1927). The banner writes it and the delivery task reads it, so
/// it is a plain object: nothing redraws when it changes.
@MainActor
final class FeedbackBannerHold {
    private var touched = false
    private var focused = false

    var isHeld: Bool { FeedbackBannerPolicy.timerIsHeld(touched: touched, focused: focused) }

    func setTouched(_ value: Bool) { touched = value }
    func setFocused(_ value: Bool) { focused = value }
    func reset() { touched = false; focused = false }

    /// Whether the listener is on the Margin card, by touch or by focus: the tone-only card's timer waits (#3720).
    /// One card is on screen at a time, so one hold serves the app.
    static let marginCard = FeedbackBannerHold()

    /// Waits while the listener is on the card, a second at a time. At most `maxSeconds` more, so a touch that
    /// SwiftUI never reports as ended can't keep the card forever (#1927, #3720).
    func waitWhileHeld(
        maxSeconds: Int = 30,
        sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws {
        var heldSeconds = 0
        while isHeld, heldSeconds < maxSeconds {
            try await sleep(.seconds(1))
            heldSeconds += 1
        }
    }
}

private struct FeedbackBannerHoldKey: EnvironmentKey {
    static let defaultValue: FeedbackBannerHold? = nil
}

private struct UserFeedbackDeliveryEffectsKey: EnvironmentKey {
    static let defaultValue = UserFeedbackDeliveryEffects.live
}

extension EnvironmentValues {
    var feedbackDeliveryEffects: UserFeedbackDeliveryEffects {
        get { self[UserFeedbackDeliveryEffectsKey.self] }
        set { self[UserFeedbackDeliveryEffectsKey.self] = newValue }
    }

    var feedbackBannerHold: FeedbackBannerHold? {
        get { self[FeedbackBannerHoldKey.self] }
        set { self[FeedbackBannerHoldKey.self] = newValue }
    }
}

/// The controls a floating banner must not cover, such as a Paste (#6208). Each says here that it is on screen; while any
/// is, the root's floating banner steps aside and the first of them draws the banner right above itself
/// (`FeedbackBannerSurroundings.placement`). One shared list, not an environment value: the Library sits in the tab view,
/// and the second try (0428472) never moved there.
@MainActor
@Observable
final class FeedbackKeepClearRegistry {
    static let shared = FeedbackKeepClearRegistry()

    /// In the order they came on screen; the first draws the banner.
    private(set) var onScreen: [UUID] = []

    var isEmpty: Bool { onScreen.isEmpty }

    func set(_ id: UUID, onScreen shown: Bool) {
        if shown { if !onScreen.contains(id) { onScreen.append(id) } } else { onScreen.removeAll { $0 == id } }
    }
}

/// Marks a control the floating banner must keep clear of, and draws the banner above it while it is on screen (#6208).
@MainActor
private struct FeedbackBannerKeepClear: ViewModifier {
    @EnvironmentObject private var model: Gate1AppModel
    @State private var id = UUID()
    private let registry = FeedbackKeepClearRegistry.shared

    /// The banner this control draws: only the first control on screen draws it, and only what would otherwise float.
    private var banner: UserFeedbackEvent? {
        guard registry.onScreen.first == id, !model.recordingNavigationIsLocked, model.playbackFeedbackTag == nil,
              let event = model.feedbackEvent,
              FeedbackBannerSurroundings.placement(kind: event.kind, keepClearOnScreen: true) == .aboveKeepClearControl
        else { return nil }
        return event
    }

    func body(content: Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let banner { UserFeedbackBanner(feedback: banner, topInset: 0) }
            content
        }
        .onAppear { registry.set(id, onScreen: true) }
        .onDisappear { registry.set(id, onScreen: false) }
    }
}

extension View {
    /// While this view is on screen a banner never covers it: the banner is drawn right above it instead (#6208). For
    /// controls the listener must reach while a banner may be up, such as a Paste.
    func feedbackBannerKeepClear() -> some View { modifier(FeedbackBannerKeepClear()) }
}
