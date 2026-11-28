import XCTest
import SessionKit
import SessionKitSharing

/// #5312: a Share Margins card says "pauses shortened" only for a voice that goes Without ums with its pause step done.
final class ShareCardCleanupSummaryTests: XCTestCase {
    func testOnlyAWithoutUmsVoiceWhosePauseStepWorkedClaimsItsPauses() {
        struct Row {
            let name: String
            let version: ShareMarginRepresentationChoice
            let failed: Bool
            let pauses: Int
        }
        let rows = [
            Row(name: "Without ums, pauses found", version: .cleaned, failed: false, pauses: 2),
            Row(name: "Without ums, pause analysis failed", version: .cleaned, failed: true, pauses: 0),
            Row(name: "fell back to As recorded", version: .original, failed: false, pauses: 0),
            Row(name: "fell back to As recorded, pause analysis failed", version: .original, failed: true, pauses: 0),
            Row(name: "Words only", version: .textOnly, failed: false, pauses: 0),
            Row(name: "Words only, pause analysis failed", version: .textOnly, failed: true, pauses: 0),
        ]
        for row in rows {
            XCTAssertEqual(
                ShareCardCleanupSummary.pausesShortened(marked: 2, displayedVersion: row.version, pauseAnalysisFailed: row.failed),
                row.pauses, row.name)
        }
    }

    /// The failed card in the Test Desk look on #5180 read "25 words removed, 2 pauses shortened" above the failure line.
    func testAFailedVoiceCountsOnlyTheWordsRemoved() {
        let pauses = ShareCardCleanupSummary.pausesShortened(marked: 2, displayedVersion: .cleaned, pauseAnalysisFailed: true)
        XCTAssertEqual(ShareCleanupWords.changeSummary(wordsRemoved: 25, pausesShortened: pauses), "25 words removed")
        let fellBack = ShareCardCleanupSummary.pausesShortened(marked: 2, displayedVersion: .original, pauseAnalysisFailed: true)
        XCTAssertEqual(ShareCleanupWords.changeSummary(wordsRemoved: 25, pausesShortened: fellBack), "25 words removed")
    }
}
