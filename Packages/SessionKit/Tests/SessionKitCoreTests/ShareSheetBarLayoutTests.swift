import XCTest
@testable import SessionKit

/// How the Share Margins sheet draws its pinned send bar at each text size and orientation (#5335).
final class ShareSheetBarLayoutTests: XCTestCase {
    func testTheModeForEachTextSizeAndOrientation() {
        XCTAssertEqual(ShareSheetBarLayout.mode(accessibilityTextSize: false, compactHeight: false), .standard)
        XCTAssertEqual(ShareSheetBarLayout.mode(accessibilityTextSize: true, compactHeight: false), .tallAccessibility)
        XCTAssertEqual(ShareSheetBarLayout.mode(accessibilityTextSize: false, compactHeight: true), .compactHeight)
        XCTAssertEqual(ShareSheetBarLayout.mode(accessibilityTextSize: true, compactHeight: true), .compactHeight,
                       "sideways wins over the text size")
    }

    func testOnlyTheStandardBarCarriesTheFileCaption() {
        XCTAssertTrue(ShareSheetBarLayout.Mode.standard.fileCaptionInBar, "portrait at standard sizes is unchanged")
        XCTAssertFalse(ShareSheetBarLayout.Mode.tallAccessibility.fileCaptionInBar)
        XCTAssertFalse(ShareSheetBarLayout.Mode.compactHeight.fileCaptionInBar)
    }

    func testOnlyTheStandardBarCarriesTheLinkStatusLines() {
        XCTAssertTrue(ShareSheetBarLayout.Mode.standard.linkStatusInBar, "portrait at standard sizes is unchanged")
        XCTAssertFalse(ShareSheetBarLayout.Mode.tallAccessibility.linkStatusInBar, "#5411: they filled the sheet at AX5")
        XCTAssertFalse(ShareSheetBarLayout.Mode.compactHeight.linkStatusInBar)
    }

    func testOnlySidewaysTheActionsShareOneRow() {
        XCTAssertFalse(ShareSheetBarLayout.Mode.standard.actionsShareOneRow)
        XCTAssertFalse(ShareSheetBarLayout.Mode.tallAccessibility.actionsShareOneRow)
        XCTAssertTrue(ShareSheetBarLayout.Mode.compactHeight.actionsShareOneRow)
    }

    func testTheStepLineLimitByMode() {
        XCTAssertNil(ShareSheetBarLayout.Mode.standard.stepLineLimit, "standard keeps the step line's own rule (#3839)")
        XCTAssertEqual(ShareSheetBarLayout.Mode.tallAccessibility.stepLineLimit, 2)
        XCTAssertEqual(ShareSheetBarLayout.Mode.compactHeight.stepLineLimit, 1)
    }
}
