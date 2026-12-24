import XCTest
@testable import SessionKit

/// #6166: Now's controls. Export and Share come into the dock with the completion offer and stay to the end, never
/// beside the end-of-item share pill; Next in queue is drawn once.
final class PlayerNowControlsTests: XCTestCase {
    private func line(
        _ completion: PlaybackCompletionOffer.Presence, finished: Bool = false, compact: Bool = false,
        friend: Bool = false, skim: Bool = false, pill: Bool = false
    ) -> PlayerNowControls.EndLine {
        PlayerNowControls.endLine(completion: completion, finished: finished, compact: compact,
                                  friendMarginPlaying: friend, skimPlaying: skim, pillIsShareCallout: pill)
    }

    func testNothingBeforeTheCompletionOffer() {
        XCTAssertEqual(line(.notYet), .empty)
        XCTAssertTrue(PlayerNowControls.menuIncludesExport(endLine: line(.notYet)), "Export is in the ⋯ mid-item")
    }

    func testMarkCompleteExportAndShareTogetherAtTheOffer() {
        let offered = line(.offered)
        XCTAssertEqual(offered, .init(markComplete: true, export: true, share: true))
        XCTAssertFalse(PlayerNowControls.menuIncludesExport(endLine: offered), "one Export door on Now")
    }

    func testExportAndShareStayOnceMarkCompleteIsTappedAndOnceFinished() {
        XCTAssertEqual(line(.alreadyComplete), .init(markComplete: false, export: true, share: true))
        XCTAssertEqual(line(.noLibraryRow), .init(markComplete: false, export: true, share: true))
        XCTAssertEqual(line(.notYet, finished: true), .init(markComplete: false, export: true, share: true))
        XCTAssertEqual(line(.offered, finished: true), .init(markComplete: false, export: true, share: true))
    }

    func testNothingOnTheCompactPanesDuringAFriendsMarginOrSkim() {
        XCTAssertEqual(line(.offered, compact: true), .empty)
        XCTAssertEqual(line(.offered, friend: true), .empty)
        XCTAssertEqual(line(.offered, skim: true), .empty)
        XCTAssertTrue(line(.offered, skim: true).isEmpty)
    }

    func testTheEndSharePillIsTheOneSharePromptAtTheEnd() {
        XCTAssertEqual(line(.alreadyComplete, finished: true, pill: true), .init(markComplete: false, export: true, share: false))
        XCTAssertEqual(line(.offered, pill: true), .init(markComplete: true, export: true, share: false))
    }

    func testNextInQueueIsDrawnOnce() {
        XCTAssertTrue(PlayerNowControls.transportShowsQueueNext(hasQueuedNext: true, chapterRowOffersNextInQueue: false))
        XCTAssertFalse(PlayerNowControls.transportShowsQueueNext(hasQueuedNext: true, chapterRowOffersNextInQueue: true))
        XCTAssertFalse(PlayerNowControls.transportShowsQueueNext(hasQueuedNext: false, chapterRowOffersNextInQueue: false))
    }

    /// #5970: the end line's words take the largest accessibility size at which "Mark complete" stays on one line beside
    /// the two 44 pt icons. The widths are a table for the rule (accessibility1, 2, 3), not real fonts; the app test checks
    /// the drawn line.
    func testEndLineTextSizeIsTheLargestWhereMarkCompleteStaysOnOneLine() {
        let labels: [Double] = [190, 225, 262]
        let icons = 2 * (14.0 + 44.0)
        let rows: [(width: Double, expected: Int?, why: String)] = [
            (331, 0, "iPhone SE upright: 375 less the dock's 44"),
            (358, 1, "a 402 pt phone"),
            (576, 2, "an iPad: the dock's 620 cap less 44"),
            (225 + icons, 1, "exactly at the limit fits"),
            (225 + icons - 0.5, 0, "half a point short does not"),
            (190 + icons - 1, nil, "no size fits"),
            (0, nil, "before the window is measured"),
        ]
        for row in rows {
            XCTAssertEqual(PlayerNowControls.endLineTextSizeIndex(rowWidth: row.width, labelWidths: labels),
                           row.expected, row.why)
        }
        XCTAssertNil(PlayerNowControls.endLineTextSizeIndex(rowWidth: 600, labelWidths: []), "no sizes measured")
    }
}
