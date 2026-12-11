import Foundation
import XCTest
@testable import SessionKit

/// #5736: the stop line and the strip the sleep popover shows when it is reopened.
final class SleepTimerStopPreviewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private typealias Queued = SleepTimerStopPreview.QueuedItem

    private func minutes(_ secondsLeft: Double) -> SleepTimerState {
        .armed(mode: .minutes45, deadline: now.addingTimeInterval(secondsLeft), chapterId: nil)
    }

    private func line(_ state: SleepTimerState, current: Double?, _ queued: [Queued] = []) -> String? {
        SleepTimerStopPreview.line(state: state, now: now, noun: .episode, currentRemainingSeconds: current, queued: queued)
    }

    func testEveryStopLine() {
        let tides = Queued(title: "Field Notes on Tides", seconds: 1_200)
        let other = Queued(title: "Another", seconds: 600)
        XCTAssertNil(line(.inactive, current: 100))
        XCTAssertEqual(line(.armed(mode: .endOfItem, deadline: nil, chapterId: nil), current: 100, [tides]), "Stops when this episode ends")
        XCTAssertEqual(line(.armed(mode: .endOfChapter, deadline: nil, chapterId: "a"), current: 100), "Stops when this chapter ends")
        XCTAssertEqual(line(.expiryDeferred(mode: .minutes15), current: 100), "Pauses after recording")
        XCTAssertEqual(line(minutes(600), current: 900, [tides]), "Stops during this episode")
        XCTAssertEqual(line(minutes(900), current: 900, [tides]), "Stops during this episode", "at the boundary it stops in this one")
        XCTAssertEqual(line(minutes(901), current: 900, [tides]), "Stops 1 min into Field Notes on Tides")
        XCTAssertEqual(line(minutes(2_700), current: 1_500, [tides, other]), "Stops 20 min into Field Notes on Tides")
        XCTAssertEqual(line(minutes(2_700), current: 1_380, [tides, other]), "Stops 2 min into Another")
        XCTAssertEqual(line(minutes(2_700), current: 1_000, [tides, other]), "Stops 9 min into Another")
        XCTAssertEqual(line(minutes(2_700), current: 600, [tides, other]), "Everything queued ends first")
        XCTAssertEqual(line(minutes(2_700), current: 600), "This episode ends first")
        XCTAssertEqual(line(minutes(2_700), current: 600, [Queued(title: "Unknown", seconds: nil), tides]), "Plays on into the queue")
        XCTAssertEqual(line(minutes(2_700), current: nil, [tides]), "Plays on into the queue")
        XCTAssertNil(line(minutes(2_700), current: nil), "nothing true to say with no length and no queue")
    }

    func testTheStripForEndOfItemStopsAtTheEndOfTheFirstSegment() throws {
        let strip = try XCTUnwrap(SleepTimerStopPreview.strip(
            state: .armed(mode: .endOfItem, deadline: nil, chapterId: nil), now: now, currentRemainingSeconds: 1_380,
            queued: [Queued(title: "B", seconds: 1_200), Queued(title: "C", seconds: 600)]))
        XCTAssertEqual(strip.segments.map(\.playsFraction), [1, 0, 0])
        XCTAssertEqual(strip.stopIndex, 0)
        XCTAssertEqual(strip.stopFraction, 1)
    }

    func testTheStripSplitsTheSegmentTheMinutesStopIn() throws {
        let strip = try XCTUnwrap(SleepTimerStopPreview.strip(
            state: minutes(1_800), now: now, currentRemainingSeconds: 1_200,
            queued: [Queued(title: "B", seconds: 1_200), Queued(title: "C", seconds: 600)]))
        XCTAssertEqual(strip.segments.map(\.playsFraction), [1, 0.5, 0])
        XCTAssertEqual(strip.stopIndex, 1)
        XCTAssertEqual(strip.stopFraction, 0.5)
        // 300 wide, two 4 pt gaps: 292 shared 1200:1200:600.
        let widths = strip.widths(totalWidth: 300, gap: 4, minimum: 16)
        XCTAssertEqual(widths.reduce(0, +), 292, accuracy: 0.001)
        XCTAssertEqual(widths[0], 116.8, accuracy: 0.001)
        XCTAssertEqual(strip.stopX(totalWidth: 300, gap: 4, minimum: 16), 116.8 + 4 + 58.4, accuracy: 0.001)
    }

    func testAStopAfterEveryDrawnSegmentSitsAtTheEnd() throws {
        let strip = try XCTUnwrap(SleepTimerStopPreview.strip(
            state: minutes(3_600), now: now, currentRemainingSeconds: 60, queued: [Queued(title: "B", seconds: 60)]))
        XCTAssertEqual(strip.segments.map(\.playsFraction), [1, 1])
        XCTAssertEqual(strip.stopIndex, 1)
        XCTAssertEqual(strip.stopX(totalWidth: 200, gap: 4, minimum: 16), 200, accuracy: 0.001)
    }

    func testAShortSegmentKeepsTheMinimumWidth() {
        let widths = SleepTimerStopPreview.widths(seconds: [6_120, 30, 1_200], totalWidth: 320, gap: 4, minimum: 16)
        XCTAssertEqual(widths[1], 16)
        XCTAssertEqual(widths.reduce(0, +), 312, accuracy: 0.001)
        XCTAssertGreaterThan(widths[0], widths[2])
        // A two-hour episode stays inside the strip.
        XCTAssertLessThanOrEqual(widths.reduce(0, +) + 8, 320.0001)
    }

    func testTheStripIsHiddenWhenItCantBeTrue() {
        let b = Queued(title: "B", seconds: 600)
        XCTAssertNil(SleepTimerStopPreview.strip(state: minutes(900), now: now, currentRemainingSeconds: 600, queued: []), "nothing queued")
        XCTAssertNil(SleepTimerStopPreview.strip(state: minutes(900), now: now, currentRemainingSeconds: nil, queued: [b]), "no time left known")
        XCTAssertNil(SleepTimerStopPreview.strip(
            state: minutes(900), now: now, currentRemainingSeconds: 600, queued: [Queued(title: "?", seconds: nil)]), "unknown length")
        XCTAssertNil(SleepTimerStopPreview.strip(
            state: .armed(mode: .endOfChapter, deadline: nil, chapterId: "a"), now: now, currentRemainingSeconds: 600, queued: [b]),
            "End of Chapter with no chapter time left known")
        XCTAssertNil(SleepTimerStopPreview.strip(state: .expiryDeferred(mode: .minutes15), now: now, currentRemainingSeconds: 600, queued: [b]))
    }

    func testAtMostThreeQueuedItemsAreDrawn() throws {
        let queued = (1...5).map { Queued(title: "Q\($0)", seconds: 600) }
        let strip = try XCTUnwrap(SleepTimerStopPreview.strip(
            state: .armed(mode: .endOfItem, deadline: nil, chapterId: nil), now: now, currentRemainingSeconds: 600, queued: queued))
        XCTAssertEqual(strip.segments.count, 1 + SleepTimerStopPreview.maximumQueuedSegments)
    }

    /// #5736 Design, Screens 8: End of Chapter draws the strip too, with the stop inside the item playing (audit on
    /// 04b621a found it hidden).
    func testEndOfChapterStopsInsideTheItemPlaying() throws {
        let strip = try XCTUnwrap(SleepTimerStopPreview.strip(
            state: .armed(mode: .endOfChapter, deadline: nil, chapterId: "a"), now: now, currentRemainingSeconds: 1_200,
            queued: [Queued(title: "B", seconds: 600)], chapterRemainingSeconds: 300))
        XCTAssertEqual(strip.stopIndex, 0)
        XCTAssertEqual(strip.stopFraction, 0.25, accuracy: 0.0001)
        XCTAssertEqual(strip.segments.map(\.playsFraction), [0.25, 0])
        XCTAssertNil(SleepTimerStopPreview.strip(
            state: .armed(mode: .endOfChapter, deadline: nil, chapterId: "a"), now: now, currentRemainingSeconds: 1_200,
            queued: [Queued(title: "?", seconds: nil)], chapterRemainingSeconds: 300), "a queued length unknown")
    }

    /// Screens: at accessibility sizes the popover grows to the window less 16 pt each side (audit on 125b513 found it
    /// held at 345 pt on a 440 pt phone).
    func testThePopoverGrowsToTheWindowAtAccessibilitySizes() {
        XCTAssertEqual(SleepTimerStopPreview.popoverWidth(windowWidth: 440, accessibilitySize: false), 345)
        XCTAssertEqual(SleepTimerStopPreview.popoverWidth(windowWidth: 440, accessibilitySize: true), 408)
        XCTAssertEqual(SleepTimerStopPreview.popoverWidth(windowWidth: 375, accessibilitySize: true), 343)
        XCTAssertEqual(SleepTimerStopPreview.popoverWidth(windowWidth: nil, accessibilitySize: true), 345, "before the window is measured")
        XCTAssertEqual(SleepTimerStopPreview.popoverWidth(windowWidth: 1_024, accessibilitySize: true), 540, "an iPad window")
    }
}
