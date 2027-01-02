import Foundation
@testable import SessionKit
import XCTest

/// #6157: on Build 39 a friend's Margin playing at the end of an item left the dock with only "Return to Source", so
/// the owner could not answer it.
final class PlayerDockMarginRowsTests: XCTestCase {
    func testAFriendsMarginPlayingKeepsAddAMarginOnEveryDock() {
        for finished in [false, true] {
            for compact in [false, true] {
                let rows = PlayerDockMarginRows.rows(friendMarginPlaying: true, skimPlaying: false, finished: finished, compact: compact)
                XCTAssertEqual(rows.first, .addMargin, "finished \(finished) compact \(compact)")
                XCTAssertEqual(rows.contains(.returnToSourceLine), !compact, "Under the row only where its room is kept (#6349)")
                XCTAssertEqual(PlayerDockMarginRows.returnsToSourceAboveDock(friendMarginPlaying: true, compact: compact), compact,
                               "Return to Source stays on offer: above a compact dock")
                XCTAssertFalse(rows.contains(.markComplete), "Mark complete stays hidden while a friend's Margin plays")
            }
        }
    }

    /// #6349: on a compact dock the rows under a friend's Margin are exactly the rows without one, so Add a Margin stays.
    func testAFriendsMarginAddsNothingToACompactDocksRows() {
        for finished in [false, true] {
            XCTAssertEqual(
                PlayerDockMarginRows.rows(friendMarginPlaying: true, skimPlaying: false, finished: finished, compact: true),
                PlayerDockMarginRows.rows(friendMarginPlaying: false, skimPlaying: false, finished: finished, compact: true))
        }
        XCTAssertFalse(PlayerDockMarginRows.returnsToSourceAboveDock(friendMarginPlaying: false, compact: true))
    }

    func testSkimStillReplacesTheRowWithItsReturn() {
        XCTAssertEqual(PlayerDockMarginRows.rows(friendMarginPlaying: false, skimPlaying: true, finished: false, compact: false),
                       [.returnFromSkimButton])
    }

    func testOrdinaryPlaybackKeepsTheRowAndNowsMarkComplete() {
        XCTAssertEqual(PlayerDockMarginRows.rows(friendMarginPlaying: false, skimPlaying: false, finished: false, compact: false),
                       [.addMargin, .markComplete])
        XCTAssertEqual(PlayerDockMarginRows.rows(friendMarginPlaying: false, skimPlaying: false, finished: false, compact: true),
                       [.addMargin])
        XCTAssertEqual(PlayerDockMarginRows.rows(friendMarginPlaying: false, skimPlaying: false, finished: true, compact: false),
                       [.addMargin])
    }
}
