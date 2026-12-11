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
}
