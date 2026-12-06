import Foundation
@testable import SessionKit
import XCTest

/// #5490: in iPhone landscape at accessibility-large the player's stacked dock left the Now, Timeline or Margins pane
/// about 130 pt (one line of passage, no full Timeline or Margins row, a strip too short to drag). The player now splits
/// on a phone held on its side: controls on the left, the pane the whole height on the right (`PlayerSplitLayout`).
final class PlayerSplitLayoutTests: XCTestCase {
    private struct Phone {
        let name: String
        let width: Double
        let height: Double
        let side: Double
        let bottom: Double
    }

    /// Landscape windows and safe areas (leading = trailing, bottom).
    private static let phones = [
        Phone(name: "iPhone SE (3rd gen.)", width: 667, height: 375, side: 0, bottom: 0),
        Phone(name: "iPhone 16e", width: 844, height: 390, side: 47, bottom: 21),
        Phone(name: "iPhone 17 Pro", width: 874, height: 402, side: 62, bottom: 21),
        Phone(name: "iPhone 17 Pro Max", width: 956, height: 440, side: 62, bottom: 21),
        // The app-hosted layout tests mount the screen with no safe area of its own.
        Phone(name: "a test window", width: 667, height: 375, side: 0, bottom: 0),
    ]

    /// The bottom of a landscape iPhone's navigation bar, from the top of the window. The bar is 32 pt in a compact
    /// height (UIKit's landscape bar) and the status bar is hidden; 44 pt is the regular bar, the worst case kept here.
    private static let barBottoms: [Double] = [32, 44]

    /// The least height the pane's content gets under its switch. At accessibility-large the passage's body text is
    /// about 40 pt a line, so three lines and the page's own padding fit with room for a 40 pt drag (#5490 Done when 1
    /// and 2); the stacked dock left about 70 pt of passage. The Back to playing band (`BoundedDockHeight.nowPaneReserve`)
    /// fits in it with a tap target of page above it.
    static let paneContentMinimum: Double = 230

    private func split(_ phone: Phone) throws -> PlayerSplitLayout.Split {
        try XCTUnwrap(PlayerSplitLayout.decide(
            width: phone.width, height: phone.height, safeLeading: phone.side, safeTrailing: phone.side,
            safeBottom: phone.bottom, isPhone: true), "\(phone.name) in landscape splits")
    }

    func testEveryPhoneInLandscapeSplits() throws {
        for phone in Self.phones { _ = try split(phone) }
    }

    func testPortraitAndIPadKeepTheStackedLayout() {
        for phone in Self.phones {
            XCTAssertNil(PlayerSplitLayout.decide(
                width: phone.height, height: phone.width, safeLeading: 0, safeTrailing: 0, safeBottom: phone.side,
                isPhone: true), "\(phone.name) in portrait")
        }
        // An iPad, full screen in landscape and in a short, wide Split View or Stage Manager window.
        for (width, height) in [(1180.0, 820.0), (1366, 1024), (700, 380), (980, 400)] {
            XCTAssertNil(PlayerSplitLayout.decide(
                width: width, height: height, safeLeading: 0, safeTrailing: 0, safeBottom: 20, isPhone: false),
                "an iPad window \(width) x \(height)")
        }
    }

    func testTheColumnIsBetween300And340Points() throws {
        for phone in Self.phones {
            let split = try split(phone)
            XCTAssertGreaterThanOrEqual(split.columnWidth, 300, phone.name)
            XCTAssertLessThanOrEqual(split.columnWidth, 340, phone.name)
        }
    }

    func testColumnSeparationAndPaneFitInsideTheSideInsets() throws {
        for phone in Self.phones {
            let split = try split(phone)
            XCTAssertGreaterThanOrEqual(split.leadingInset, max(phone.side, PlayerSplitLayout.minimumSideInset), phone.name)
            XCTAssertGreaterThanOrEqual(split.trailingInset, max(phone.side, PlayerSplitLayout.minimumSideInset), phone.name)
            let sides: Double = split.leadingInset + split.trailingInset
            let total: Double = sides + split.columnWidth + split.separation + split.paneWidth
            XCTAssertEqual(total, phone.width, accuracy: 0.5, phone.name)
            XCTAssertGreaterThan(split.paneWidth, split.columnWidth * 0.9, "\(phone.name): the pane is the larger part or close")
        }
    }

    func testTheSwitchLeavesRoomForTimelinesButtons() throws {
        for phone in Self.phones {
            let split = try split(phone)
            let switchAndButtons: Double = split.switchWidth + PlayerSplitLayout.switchTrailingRoom
            XCTAssertLessThanOrEqual(switchAndButtons, split.paneWidth + 0.5, phone.name)
            // Three slots of at least a 44 pt target each, with the switch's padding and gaps.
            let threeSlots: Double = 3 * 44
            let paddingAndGaps: Double = 16
            XCTAssertGreaterThanOrEqual(split.switchWidth, threeSlots + paddingAndGaps, phone.name)
        }
    }

    func testThePaneIsTallEnoughForThreeLinesAndADrag() throws {
        for phone in Self.phones {
            let split = try split(phone)
            for barBottom in Self.barBottoms {
                let content = PlayerSplitLayout.paneContentHeight(
                    split, height: phone.height, contentTop: barBottom, safeBottom: phone.bottom)
                XCTAssertGreaterThanOrEqual(content, Self.paneContentMinimum, "\(phone.name), bar to \(barBottom)")
                let bandAndThreeLines: Double = BoundedDockHeight.nowPaneReserve + 120
                XCTAssertGreaterThanOrEqual(content, bandAndThreeLines,
                                            "\(phone.name), bar to \(barBottom): Back to playing's band and three lines")
            }
        }
    }

    /// What the stacked dock left the pane, measured by the Test Desk on #5458 at 2f00d2e (iPhone 17 Pro landscape,
    /// accessibility-large): about 130 pt from the top edge to the dock line, shared with the Back button. The split
    /// must give the pane's content well over twice that much.
    func testTheSplitGivesThePaneMoreThanTwiceWhatTheStackedDockLeft() throws {
        let pro = try split(Self.phones[2])
        let content = PlayerSplitLayout.paneContentHeight(pro, height: 402, contentTop: 44, safeBottom: 21)
        let stackedLeft: Double = 130
        XCTAssertGreaterThan(content, stackedLeft * 2 - 30)
        XCTAssertGreaterThan(content, 230)
    }

    func testAPhoneWithNoHomeIndicatorKeepsRoomUnderTheControls() throws {
        let se = try split(Self.phones[0])
        XCTAssertEqual(se.extraBottom, PlayerSplitLayout.minimumBottom)
        let pro = try split(Self.phones[2])
        XCTAssertEqual(pro.extraBottom, 0)
    }
}
