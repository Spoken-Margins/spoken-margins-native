import XCTest
import SessionKit
import SessionKitSharing

/// #5312, #5462: a Share Margins card says "pauses shortened" for every struck pause of a voice that goes Without ums,
/// including the word-gap pauses it still cuts when the long-pause check fails.
final class ShareCardCleanupSummaryTests: XCTestCase {
    func testOnlyAWithoutUmsVoiceClaimsItsPauses() {
        let rows: [(name: String, version: ShareMarginRepresentationChoice, pauses: Int)] = [
            ("Without ums", .cleaned, 2),
            ("fell back to As recorded", .original, 0),
            ("Words only", .textOnly, 0),
        ]
        for row in rows {
            XCTAssertEqual(ShareCardCleanupSummary.pausesShortened(marked: 2, displayedVersion: row.version), row.pauses, row.name)
        }
    }

    /// A voice that fell back to As recorded sends none of its struck pauses, so its card counts only the words removed.
    func testAFellBackVoiceCountsOnlyTheWordsRemoved() {
        let cleaned = ShareCardCleanupSummary.pausesShortened(marked: 2, displayedVersion: .cleaned)
        XCTAssertEqual(ShareCleanupWords.changeSummary(wordsRemoved: 25, pausesShortened: cleaned), "25 words removed, 2 pauses shortened")
        let fellBack = ShareCardCleanupSummary.pausesShortened(marked: 2, displayedVersion: .original)
        XCTAssertEqual(ShareCleanupWords.changeSummary(wordsRemoved: 25, pausesShortened: fellBack), "25 words removed")
    }
}
