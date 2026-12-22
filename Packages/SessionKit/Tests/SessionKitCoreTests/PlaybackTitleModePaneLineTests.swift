@testable import SessionKit
import XCTest

/// #5490 Design (2026-12-20): on its side, when the split's column leaves the title out, the Now pane names the item in
/// one quiet line, so three lines of passage stay in view at accessibility5 (Test Desk on 2d259c93c saw only the title).
/// A friend's card keeps its compact line everywhere; upright nothing changes. Here, not beside `PlaybackTitleModeTests`,
/// so it runs on Linux too.
final class PlaybackTitleModePaneLineTests: XCTestCase {
    func testOnItsSideTheLeftOutTitleIsOnePaneLine() {
        let rows: [(card: Bool, onSide: Bool?, expected: PlaybackTitleMode)] = [
            (false, nil, .full),       // upright or iPad
            (true, nil, .compact),     // upright, friend's card
            (false, true, .full),      // on its side, title in the column (the header leaves it out)
            (false, false, .paneLine), // on its side, title left out of the column
            (true, false, .compact),   // on its side, a friend's card holds the compact line
            (true, true, .compact),
        ]
        for row in rows {
            XCTAssertEqual(PlaybackTitleMode.choose(cardSlotHeld: row.card, onSideTitleInColumn: row.onSide), row.expected,
                           "card \(row.card), on its side \(String(describing: row.onSide))")
        }
        for card in [false, true] {
            XCTAssertEqual(PlaybackTitleMode.choose(cardSlotHeld: card, onSideTitleInColumn: nil),
                           PlaybackTitleMode.choose(cardSlotHeld: card), "upright keeps today's rule")
        }
    }

    func testThePaneLineNamesTheItemAndKeepsTheShowLine() {
        XCTAssertTrue(PlaybackTitleMode.paneLine.showsSeparateShowLine)
        XCTAssertTrue(PlaybackTitleMode.full.showsSeparateShowLine)
        XCTAssertFalse(PlaybackTitleMode.compact.showsSeparateShowLine)
        // It draws the item's title, never the show's name, so Voice Control answers to the title alone, as with `.full`.
        XCTAssertEqual(PlaybackTitleMode.paneLine.voiceControlNames(title: "Episode 12", sourceName: "The Show"),
                       ["Episode 12"])
        XCTAssertEqual(PlaybackTitleMode.paneLine.voiceControlNames(title: "", sourceName: "The Show"), [])
    }
}
