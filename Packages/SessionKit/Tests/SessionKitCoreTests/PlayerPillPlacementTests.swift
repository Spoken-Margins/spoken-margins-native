import Foundation
@testable import SessionKit
import XCTest

/// #5623: on its side the Next Margin pill floated over the pane's last rows on Timeline and Margins while the controls
/// column's middle stood empty (about 110 pt at standard size on an iPhone 17). It now takes a lane in the column when a
/// one-line pill fits there, and floats over the pane only on Now or when the column has no room.
final class PlayerPillPlacementTests: XCTestCase {
    private let lane = PlayerDockLayout.laneHeight

    func testUprightTheCompactDockHasTheLaneAndTheFullDockFloats() {
        for pane in PlayerDockLayout.Pane.allCases {
            XCTAssertEqual(PlayerPillPlacement.decide(pane: pane, isSplit: false, dockIsCompact: true, columnRoom: 0), .dockLane)
            XCTAssertEqual(PlayerPillPlacement.decide(pane: pane, isSplit: false, dockIsCompact: false, columnRoom: 500), .overPane)
        }
    }

    func testOnItsSideTimelineAndMarginsTakeTheColumnLaneWhenItFits() {
        for pane in [PlayerDockLayout.Pane.timeline, .margins] {
            XCTAssertEqual(PlayerPillPlacement.decide(pane: pane, isSplit: true, dockIsCompact: true, columnRoom: 110), .columnLane)
            XCTAssertEqual(PlayerPillPlacement.decide(pane: pane, isSplit: true, dockIsCompact: true, columnRoom: 20), .overPane,
                           "an iPhone SE at accessibility sizes keeps the floating pill")
        }
    }

    func testNowOnItsSideKeepsTheFloatingPillWhateverTheRoom() {
        XCTAssertEqual(PlayerPillPlacement.decide(pane: .now, isSplit: true, dockIsCompact: false, columnRoom: 300), .overPane)
    }

    func testAnExactTieGoesToTheLane() {
        XCTAssertEqual(PlayerPillPlacement.decide(pane: .margins, isSplit: true, dockIsCompact: true, columnRoom: lane), .columnLane)
        XCTAssertEqual(PlayerPillPlacement.decide(pane: .margins, isSplit: true, dockIsCompact: true, columnRoom: lane - 0.5),
                       .overPane)
    }

    private func key(_ pane: PlayerDockLayout.Pane = .timeline, split: Bool = true, size: Int = 3, title: Bool = true)
        -> PlayerPillPlacement.Key {
        PlayerPillPlacement.Key(pane: pane, isSplit: split, dockIsCompact: pane != .now, textSize: size, columnShowsTitle: title)
    }

    func testTheDecisionIsHeldWhileOnlyTheRoomChanges() {
        var hold = PlayerPillPlacement.Hold()
        XCTAssertEqual(hold.resolve(key: key(), columnHeight: 300, rowsHeight: 190, columnRoom: 110), .columnLane)
        // A pill wrapping in the lane, or a status line in the rows, leaves less room; the pill stays where it is.
        XCTAssertEqual(hold.resolve(key: key(), columnHeight: 300, rowsHeight: 260, columnRoom: 10), .columnLane)
        var floating = PlayerPillPlacement.Hold()
        XCTAssertEqual(floating.resolve(key: key(), columnHeight: 300, rowsHeight: 290, columnRoom: 10), .overPane)
        XCTAssertEqual(floating.resolve(key: key(), columnHeight: 300, rowsHeight: 190, columnRoom: 110), .overPane)
    }

    func testThePaneTheOrientationTheTextSizeAndTheTitleEachDecideAgain() {
        let changes: [(String, PlayerPillPlacement.Key)] = [
            ("pane", key(.margins)), ("orientation", key(split: false)), ("text size", key(size: 11)), ("title", key(title: false)),
        ]
        for (name, changed) in changes {
            var hold = PlayerPillPlacement.Hold()
            XCTAssertEqual(hold.resolve(key: key(), columnHeight: 300, rowsHeight: 290, columnRoom: 10), .overPane)
            let expected: PlayerPillPlacement = changed.isSplit ? .columnLane : .dockLane
            XCTAssertEqual(hold.resolve(key: changed, columnHeight: 300, rowsHeight: 190, columnRoom: 110), expected, name)
        }
    }

    func testAnUnmeasuredColumnFloatsThePillAndHoldsNothing() {
        var hold = PlayerPillPlacement.Hold()
        XCTAssertEqual(hold.resolve(key: key(), columnHeight: 0, rowsHeight: 0, columnRoom: 0), .overPane)
        XCTAssertEqual(hold.resolve(key: key(), columnHeight: 300, rowsHeight: 0, columnRoom: 300), .overPane,
                       "rows not laid out yet would read as a whole column of room")
        XCTAssertNil(hold.placement)
        XCTAssertEqual(hold.resolve(key: key(), columnHeight: 300, rowsHeight: 190, columnRoom: 110), .columnLane)
    }
}
