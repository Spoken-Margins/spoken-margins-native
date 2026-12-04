import XCTest
@testable import SessionKit

/// Settings explanations behind ⓘ (#5339): all hidden at first, one tap shows only that row's, a second hides it.
final class SettingsInfoDisclosureTests: XCTestCase {
    func testEveryExplanationStartsHidden() {
        let info = SettingsInfoDisclosure()
        for topic in SettingsInfoTopic.allCases {
            XCTAssertFalse(info.isShown(topic), "\(topic) should start hidden")
        }
    }

    func testATapShowsOnlyThatRowAndASecondTapHidesIt() {
        var info = SettingsInfoDisclosure()
        info.toggle(.shareDiagnostics)
        XCTAssertTrue(info.isShown(.shareDiagnostics))
        for topic in SettingsInfoTopic.allCases where topic != .shareDiagnostics {
            XCTAssertFalse(info.isShown(topic), "\(topic) opened with Share Diagnostics")
        }
        info.toggle(.footnotes)
        XCTAssertTrue(info.isShown(.shareDiagnostics), "opening another row closed this one")
        info.toggle(.shareDiagnostics)
        XCTAssertFalse(info.isShown(.shareDiagnostics))
        XCTAssertTrue(info.isShown(.footnotes))
        info.toggle(.footnotes)
        XCTAssertEqual(info, SettingsInfoDisclosure())
    }

    func testEveryRowHasANameForVoiceOver() {
        XCTAssertEqual(SettingsInfoTopic.allCases.count, 9) // Play over music lost its ⓘ (#4677)
        for topic in SettingsInfoTopic.allCases {
            XCTAssertFalse(topic.rowName.trimmingCharacters(in: .whitespaces).isEmpty, "\(topic) has no row name")
        }
    }

    func testExactlyTheFourDataRowsKeepAShortPrivacyLineInView() {
        XCTAssertEqual(
            Set(SettingsInfoTopic.privacyLines.keys),
            [.shareDiagnostics, .shareBeta, .marginEndPhrase, .listeningSignals])
        for (topic, line) in SettingsInfoTopic.privacyLines {
            XCTAssertFalse(line.isEmpty, "\(topic) has an empty privacy line")
            XCTAssertEqual(topic.privacyLine, line)
        }
        XCTAssertNil(SettingsInfoTopic.appVoice.privacyLine)
    }
}
