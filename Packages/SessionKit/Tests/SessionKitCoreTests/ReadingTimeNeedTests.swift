import XCTest
@testable import SessionKit

/// #6577: a listener who has the screen read aloud (Speak Screen, Speak Selection) or who uses AssistiveTouch gets
/// the same extra time on banners as a VoiceOver or Switch Control listener. Only VoiceOver and Switch Control used to.
final class ReadingTimeNeedTests: XCTestCase {
    private typealias Setting = WritableKeyPath<AssistiveReadingSettings, Bool>

    private let everySetting: [(String, Setting)] = [
        ("VoiceOver", \.voiceOver),
        ("Switch Control", \.switchControl),
        ("Speak Screen", \.speakScreen),
        ("Speak Selection", \.speakSelection),
        ("AssistiveTouch", \.assistiveTouch),
    ]

    func testWithEverySettingOffNoExtraTimeIsNeeded() {
        XCTAssertFalse(AssistiveReadingSettings().needsMoreTimeToRead)
    }

    func testEachSettingOnItsOwnAsksForMoreTime() {
        for (name, setting) in everySetting {
            var settings = AssistiveReadingSettings()
            settings[keyPath: setting] = true
            XCTAssertTrue(settings.needsMoreTimeToRead, name)
        }
    }

    /// The table: each setting on and off, for each banner kind, with and without an action. With the setting on, the
    /// banner gets exactly what VoiceOver already got (#1927): one with an action stays until closed or replaced, the
    /// others stay twice as long, and an error stays as it always has.
    func testEachSettingGivesEveryBannerKindTheVoiceOverTiming() {
        let expectedOn: [FeedbackBannerPolicy.Kind: [Bool: Double?]] = [
            .success: [false: 6, true: nil],
            .warning: [false: 12, true: nil],
            .error: [false: nil, true: nil],
        ]
        let expectedOff: [FeedbackBannerPolicy.Kind: [Bool: Double?]] = [
            .success: [false: 3, true: 8],
            .warning: [false: 6, true: 6],
            .error: [false: nil, true: nil],
        ]
        for (name, setting) in everySetting {
            for on in [false, true] {
                var settings = AssistiveReadingSettings()
                settings[keyPath: setting] = on
                for kind in [FeedbackBannerPolicy.Kind.success, .warning, .error] {
                    for offersAction in [false, true] {
                        let seconds = FeedbackBannerPolicy.autoDismissSeconds(
                            for: kind, offersAction: offersAction,
                            assistiveTechnologyRunning: settings.needsMoreTimeToRead
                        )
                        let expected = (on ? expectedOn : expectedOff)[kind]![offersAction]!
                        XCTAssertEqual(seconds, expected, "\(name) \(on ? "on" : "off"), \(kind), action \(offersAction)")
                    }
                }
            }
        }
    }

    /// The other timed cards ask the same decision, so each setting holds them too.
    func testEachSettingHoldsTheOtherTimedCards() {
        for (name, setting) in everySetting {
            var settings = AssistiveReadingSettings()
            settings[keyPath: setting] = true
            let more = settings.needsMoreTimeToRead
            XCTAssertNil(ClipboardLinkOffer.autoDismissDelay(assistiveTechnologyRunning: more), name)
            XCTAssertTrue(TrashUndoPolicy.staysUntilDismissed(assistiveTechnologyRunning: more), name)
        }
    }

    /// A setting that changes while the app runs changes the next answer: nothing is remembered from before.
    func testTurningASettingOffGivesTheUsualTimersBack() {
        for (name, setting) in everySetting {
            var settings = AssistiveReadingSettings()
            settings[keyPath: setting] = true
            settings[keyPath: setting] = false
            XCTAssertFalse(settings.needsMoreTimeToRead, name)
        }
    }

    /// Notes with no close button (the catalog drawer's Undo toast, the first-run done line) get twice the time with
    /// any of the settings on, and their usual time with all of them off.
    func testANoteWithNoCloseButtonStaysTwiceAsLongForEachSetting() {
        XCTAssertEqual(ReadingTime.seconds(usual: CatalogPackWords.toastSeconds, needsMoreTimeToRead: false), 6)
        for (name, setting) in everySetting {
            var settings = AssistiveReadingSettings()
            settings[keyPath: setting] = true
            XCTAssertEqual(
                ReadingTime.seconds(usual: CatalogPackWords.toastSeconds, needsMoreTimeToRead: settings.needsMoreTimeToRead),
                12, name
            )
            XCTAssertEqual(ReadingTime.seconds(usual: 2, needsMoreTimeToRead: settings.needsMoreTimeToRead), 4, name)
        }
    }
}
