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

    func testTheSameKeyKeepsItsDecisionWhileTheRoomStaysOnOneSide() {
        var hold = PlayerPillPlacement.Hold()
        XCTAssertNil(hold.begin(key: key()))
        XCTAssertEqual(hold.settle(key: key(), columnHeight: 300, rowsHeight: 190, columnRoom: 110), .columnLane)
        XCTAssertEqual(hold.settle(key: key(), columnHeight: 300, rowsHeight: 230, columnRoom: 70), .columnLane)
        XCTAssertEqual(hold.begin(key: key()), .columnLane, "the same key keeps its decision")
    }

    /// Audit on eda0757: a new item's longer title, a sleep tag or "Preparing voice…" grows the column's rows with no
    /// change of key. The held lane then pushed the rows into the column's scroll, which rests them at the bottom, so the
    /// lane (its first row) scrolled out of view with the pill in it. The other way round a short title after a long one
    /// left the pill over the pane's last rows with room in the column. The rows are measured without the lane, so the
    /// room never depends on the pill and re-deciding from it can't flap.
    func testTheRoomCrossingTheLanesHeightDecidesAgainForTheSameKey() {
        var hold = PlayerPillPlacement.Hold()
        _ = hold.begin(key: key())
        XCTAssertEqual(hold.settle(key: key(), columnHeight: 300, rowsHeight: 240, columnRoom: lane + 4), .columnLane)
        XCTAssertEqual(hold.settle(key: key(), columnHeight: 300, rowsHeight: 290, columnRoom: 10), .overPane,
                       "the next item's title wraps to three lines: no room for the lane")
        XCTAssertEqual(hold.begin(key: key()), .overPane, "the new decision is the one held")
        XCTAssertEqual(hold.settle(key: key(), columnHeight: 300, rowsHeight: 190, columnRoom: 110), .columnLane,
                       "a short title after a long one gives the lane back")
        XCTAssertEqual(hold.settle(key: key(), columnHeight: 300, rowsHeight: 0, columnRoom: 300), .columnLane,
                       "rows not laid out yet change nothing")
    }

    /// Review on 6706318: the key changed in the same update that redrew the column, so the old pane's heights decided and
    /// were kept. Now to Timeline held "no room" from Now's full dock. A new key holds nothing until it is settled.
    func testANewKeyWaitsForItsOwnHeights() {
        var hold = PlayerPillPlacement.Hold()
        XCTAssertEqual(hold.begin(key: key(.now)), .overPane, "Now needs no room, so it is decided at once")
        XCTAssertNil(hold.begin(key: key(.timeline)), "no pill while the column is still laid out for Now")
        XCTAssertEqual(hold.settle(key: key(.timeline), columnHeight: 300, rowsHeight: 190, columnRoom: 110), .columnLane)
        XCTAssertEqual(hold.begin(key: key(.now)), .overPane)
        XCTAssertEqual(hold.settle(key: key(.timeline), columnHeight: 300, rowsHeight: 290, columnRoom: 10), .overPane,
                       "a settle for an older key changes nothing")
    }

    func testThePaneTheOrientationTheTextSizeAndTheTitleEachDecideAgain() {
        let changes: [(String, PlayerPillPlacement.Key)] = [
            ("pane", key(.margins)), ("text size", key(size: 11)), ("title", key(title: false)),
        ]
        for (name, changed) in changes {
            var hold = PlayerPillPlacement.Hold()
            _ = hold.begin(key: key())
            XCTAssertEqual(hold.settle(key: key(), columnHeight: 300, rowsHeight: 290, columnRoom: 10), .overPane)
            XCTAssertNil(hold.begin(key: changed), name)
            XCTAssertEqual(hold.settle(key: changed, columnHeight: 300, rowsHeight: 190, columnRoom: 110), .columnLane, name)
        }
        var upright = PlayerPillPlacement.Hold()
        _ = upright.begin(key: key())
        _ = upright.settle(key: key(), columnHeight: 300, rowsHeight: 290, columnRoom: 10)
        XCTAssertEqual(upright.begin(key: key(split: false)), .dockLane, "upright needs no room")
    }

    func testAnUnmeasuredColumnHoldsNothing() {
        var hold = PlayerPillPlacement.Hold()
        XCTAssertNil(hold.begin(key: key()))
        XCTAssertNil(hold.settle(key: key(), columnHeight: 0, rowsHeight: 0, columnRoom: 0))
        XCTAssertNil(hold.settle(key: key(), columnHeight: 300, rowsHeight: 0, columnRoom: 300),
                     "rows not laid out yet would read as a whole column of room")
        XCTAssertEqual(hold.settle(key: key(), columnHeight: 300, rowsHeight: 190, columnRoom: 110), .columnLane)
    }
}
