import XCTest
@testable import SessionKit

/// #6577: a listener who has the screen read aloud (Speak Screen, Speak Selection) or who uses AssistiveTouch gets
/// longer banner timers. Only VoiceOver and Switch Control make a banner with a button, or a timed card, stay until
/// closed, as before (#1927): the three new settings report being on, not in use, and many sighted listeners leave
/// them on.
final class ReadingTimeNeedTests: XCTestCase {
    private typealias Setting = WritableKeyPath<AssistiveReadingSettings, Bool>

    /// Each setting, and whether it makes things stay until closed (the old VoiceOver behaviour).
    private let everySetting: [(String, Setting, staysUntilClosed: Bool)] = [
        ("VoiceOver", \.voiceOver, true),
        ("Switch Control", \.switchControl, true),
        ("Speak Screen", \.speakScreen, false),
        ("Speak Selection", \.speakSelection, false),
        ("AssistiveTouch", \.assistiveTouch, false),
    ]

    private let kinds: [FeedbackBannerPolicy.Kind] = [.success, .warning, .error]

    private func seconds(_ settings: AssistiveReadingSettings, _ kind: FeedbackBannerPolicy.Kind, action: Bool) -> Double? {
        FeedbackBannerPolicy.autoDismissSeconds(
            for: kind, offersAction: action,
            assistiveTechnologyRunning: settings.staysUntilClosed, longerTimers: settings.needsLongerTimers
        )
    }

    func testWithEverySettingOffNothingChanges() {
        let off = AssistiveReadingSettings()
        XCTAssertFalse(off.staysUntilClosed)
        XCTAssertFalse(off.needsLongerTimers)
    }

    func testEachSettingAsksForItsLevel() {
        for (name, setting, stays) in everySetting {
            var settings = AssistiveReadingSettings()
            settings[keyPath: setting] = true
            XCTAssertEqual(settings.staysUntilClosed, stays, name)
            XCTAssertTrue(settings.needsLongerTimers, name)
        }
    }

    /// The table: each setting on and off, for each banner kind, with and without a button.
    func testEachSettingGivesEveryBannerKindItsTiming() {
        let off: [FeedbackBannerPolicy.Kind: [Bool: Double?]] = [
            .success: [false: 3, true: 8], .warning: [false: 6, true: 6], .error: [false: nil, true: nil],
        ]
        // VoiceOver and Switch Control: exactly what main does (#1927).
        let stays: [FeedbackBannerPolicy.Kind: [Bool: Double?]] = [
            .success: [false: 6, true: nil], .warning: [false: 12, true: nil], .error: [false: nil, true: nil],
        ]
        // Speak Screen, Speak Selection, AssistiveTouch: every timer doubled, a button never makes it stay.
        let longer: [FeedbackBannerPolicy.Kind: [Bool: Double?]] = [
            .success: [false: 6, true: 16], .warning: [false: 12, true: 12], .error: [false: nil, true: nil],
        ]
        for (name, setting, staysUntilClosed) in everySetting {
            for on in [false, true] {
                var settings = AssistiveReadingSettings()
                settings[keyPath: setting] = on
                let expected = !on ? off : (staysUntilClosed ? stays : longer)
                for kind in kinds {
                    for action in [false, true] {
                        XCTAssertEqual(
                            seconds(settings, kind, action: action), expected[kind]![action]!,
                            "\(name) \(on ? "on" : "off"), \(kind), button \(action)"
                        )
                    }
                }
            }
        }
    }

    /// The deleted-item Undo and the clipboard card stay only for VoiceOver or Switch Control, as on main.
    func testOnlyVoiceOverAndSwitchControlHoldTheTimedCards() {
        for (name, setting, staysUntilClosed) in everySetting {
            var settings = AssistiveReadingSettings()
            settings[keyPath: setting] = true
            let held = settings.staysUntilClosed
            XCTAssertEqual(ClipboardLinkOffer.autoDismissDelay(assistiveTechnologyRunning: held) == nil, staysUntilClosed, name)
            XCTAssertEqual(TrashUndoPolicy.staysUntilDismissed(assistiveTechnologyRunning: held), staysUntilClosed, name)
        }
    }

    /// Notes with no close button (the catalog drawer's Undo toast, the first-run done line) get twice the time with
    /// any of the settings on, and their usual time with all of them off.
    func testANoteWithNoCloseButtonStaysTwiceAsLongForEachSetting() {
        XCTAssertEqual(ReadingTime.seconds(usual: CatalogPackWords.toastSeconds, needsMoreTimeToRead: false), 6)
        for (name, setting, _) in everySetting {
            var settings = AssistiveReadingSettings()
            settings[keyPath: setting] = true
            XCTAssertEqual(
                ReadingTime.seconds(usual: CatalogPackWords.toastSeconds, needsMoreTimeToRead: settings.needsLongerTimers),
                12, name
            )
            XCTAssertEqual(ReadingTime.seconds(usual: 2, needsMoreTimeToRead: settings.needsLongerTimers), 4, name)
        }
    }

    /// A setting that changes while the app runs changes the next answer: nothing is remembered from before.
    func testTurningASettingOffGivesTheUsualTimersBack() {
        for (name, setting, _) in everySetting {
            var settings = AssistiveReadingSettings()
            settings[keyPath: setting] = true
            settings[keyPath: setting] = false
            XCTAssertFalse(settings.needsLongerTimers, name)
            XCTAssertFalse(settings.staysUntilClosed, name)
        }
    }
}
