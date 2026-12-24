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
                XCTAssertTrue(rows.contains(.returnToSourceLine), "Return to Source stays on offer")
                XCTAssertFalse(rows.contains(.markComplete), "Mark complete stays hidden while a friend's Margin plays")
            }
        }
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
