import Foundation
import XCTest
@testable import SessionKit

final class SleepTimerPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)
    private var chapters: [MediaTimelineChapter] {
        [("b", 1_000), ("a", 0), ("c", 2_000)].map {
            MediaTimelineChapter(id: $0.0, title: $0.0, startMs: $0.1, transcriptSegmentId: $0.0)
        }
    }

    func testMinuteDeadlines() {
        for (mode, minutes): (SleepTimerMode, Int) in [(.minutes15, 15), (.minutes30, 30), (.minutes45, 45), (.minutes60, 60)] {
            XCTAssertEqual(SleepTimerPolicy.arm(mode, now: now, chapters: [], currentMediaTimeMs: nil),
                           .armed(mode: mode, deadline: now.addingTimeInterval(Double(minutes * 60)), chapterId: nil))
        }
    }

    func testExtendArmedUsesLaterOfDeadlineAndNow() {
        for offset: Double in [-100, 0, 100] {
            let state = SleepTimerState.armed(mode: .minutes60, deadline: now.addingTimeInterval(offset), chapterId: "old")
            XCTAssertEqual(SleepTimerPolicy.extend(state, now: now),
                           .armed(mode: .minutes15, deadline: now.addingTimeInterval(max(offset, 0) + 900), chapterId: nil))
        }
    }

    func testExtendOtherStatesStartsFifteenMinutes() {
        for state: SleepTimerState in [.inactive, .expiryDeferred(mode: .minutes30), .armed(mode: .endOfChapter, deadline: nil, chapterId: "a")] {
            XCTAssertEqual(SleepTimerPolicy.extend(state, now: now),
                           .armed(mode: .minutes15, deadline: now.addingTimeInterval(900), chapterId: nil))
        }
    }

    func testRemainingSecondsCeilClampAndExpiryAtZero() {
        for (offset, expected): (Double, Int) in [(60.01, 61), (60, 60), (0.01, 1), (0, 0), (-1.5, 0)] {
            var state = SleepTimerState.armed(mode: .minutes45, deadline: now.addingTimeInterval(offset), chapterId: nil)
            var remaining: Int? = 999
            let expiry = SleepTimerPolicy.reconcile(state: &state, remainingSeconds: &remaining, now: now,
                                                   isRecording: false, currentMediaTimeMs: nil, chapters: [])
            XCTAssertEqual(remaining, expected)
            XCTAssertEqual(expiry, expected == 0 ? .minutes45 : nil)
        }
        var state = SleepTimerState.inactive
        var remaining: Int? = 999
        XCTAssertNil(SleepTimerPolicy.reconcile(state: &state, remainingSeconds: &remaining, now: now,
                                                isRecording: false, currentMediaTimeMs: nil, chapters: []))
        XCTAssertNil(remaining)
    }

    func testExpiryDefersUntilRecordingEnds() {
        for mode: SleepTimerMode in [.minutes15, .endOfChapter] {
            var state = SleepTimerState.armed(mode: mode, deadline: mode == .endOfChapter ? nil : now, chapterId: "a")
            var remaining: Int?
            XCTAssertNil(SleepTimerPolicy.reconcile(state: &state, remainingSeconds: &remaining, now: now,
                                                    isRecording: true, currentMediaTimeMs: 1_000, chapters: chapters))
            XCTAssertEqual(state, .expiryDeferred(mode: mode))
            XCTAssertNil(SleepTimerPolicy.reconcile(state: &state, remainingSeconds: &remaining, now: now,
                                                    isRecording: true, currentMediaTimeMs: 1_000, chapters: chapters))
            XCTAssertEqual(remaining, 0)
            XCTAssertEqual(SleepTimerPolicy.reconcile(state: &state, remainingSeconds: &remaining, now: now,
                                                      isRecording: false, currentMediaTimeMs: 1_000, chapters: chapters), mode)
        }
    }

    func testChapterEligibilityAndPinnedTarget() {
        XCTAssertNil(SleepTimerPolicy.endOfChapterTarget(chapters: [], currentMediaTimeMs: nil))
        XCTAssertNil(SleepTimerPolicy.endOfChapterTarget(chapters: [chapters[1]], currentMediaTimeMs: 0))
        XCTAssertNil(SleepTimerPolicy.endOfChapterTarget(chapters: chapters, currentMediaTimeMs: 2_000))
        XCTAssertNil(SleepTimerPolicy.arm(.endOfChapter, now: now, chapters: [], currentMediaTimeMs: nil))
        XCTAssertEqual(SleepTimerPolicy.arm(.endOfChapter, now: now, chapters: chapters, currentMediaTimeMs: 1_000),
                       .armed(mode: .endOfChapter, deadline: nil, chapterId: "b"))
        for playhead: Int? in [nil, -1, 0, 999] {
            XCTAssertEqual(SleepTimerPolicy.endOfChapterTarget(chapters: chapters, currentMediaTimeMs: playhead)?.chapterId, "a")
        }
        XCTAssertEqual(SleepTimerPolicy.endOfChapterTarget(chapters: chapters, currentMediaTimeMs: 2_500, chapterId: "a")?.endMs, 1_000)
        XCTAssertEqual(SleepTimerPolicy.endOfChapterTarget(chapters: chapters, currentMediaTimeMs: 1_500, chapterId: "missing")?.chapterId, "b")
        for (playhead, expires) in [(999, false), (1_000, true), (2_500, true)] {
            var state = SleepTimerState.armed(mode: .endOfChapter, deadline: nil, chapterId: "a")
            var remaining: Int? = 123
            XCTAssertEqual(SleepTimerPolicy.reconcile(state: &state, remainingSeconds: &remaining, now: now,
                                                      isRecording: false, currentMediaTimeMs: playhead, chapters: chapters),
                           expires ? .endOfChapter : nil)
            XCTAssertEqual(remaining, 123)
        }
    }

    func testDescriptionsConfirmationsAndActiveStates() {
        XCTAssertFalse(SleepTimerPolicy.isActive(.inactive))
        XCTAssertEqual(SleepTimerPolicy.description(state: .inactive, remainingSeconds: nil), "Sleep Timer")
        XCTAssertEqual(SleepTimerPolicy.description(state: .expiryDeferred(mode: .minutes15), remainingSeconds: 0), "Pauses after recording")
        XCTAssertTrue(SleepTimerPolicy.isActive(.expiryDeferred(mode: .minutes15)))
        for mode: SleepTimerMode in [.minutes15, .minutes30, .minutes45, .minutes60, .endOfChapter] {
            let state = SleepTimerState.armed(mode: mode, deadline: nil, chapterId: nil)
            XCTAssertTrue(SleepTimerPolicy.isActive(state))
            XCTAssertEqual(SleepTimerPolicy.description(state: state, remainingSeconds: nil), mode == .endOfChapter ? "End of Chapter" : "Sleep Timer")
            for (seconds, text) in [(0, "0:00"), (9, "0:09"), (65, "1:05"), (3600, "60:00")] {
                XCTAssertEqual(SleepTimerPolicy.description(state: state, remainingSeconds: seconds), mode == .endOfChapter ? "End of Chapter" : text)
            }
            XCTAssertEqual(SleepTimerPolicy.expiryConfirmation(mode: mode), mode == .endOfChapter ? "Paused at the end of the chapter." : "Sleep timer paused playback.")
        }
    }
}

/// #5736: End of Item, its words, and what each timer means for the play queue.
final class SleepTimerEndOfItemTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    func testEndOfItemArmsWithNoDeadlineAndNeverExpiresByTheClock() {
        let state = SleepTimerPolicy.arm(.endOfItem, now: now, chapters: [], currentMediaTimeMs: nil)
        XCTAssertEqual(state, .armed(mode: .endOfItem, deadline: nil, chapterId: nil), "chapterless items can stop at their end")
        var armed = try! XCTUnwrap(state)
        var seconds: Int? = 42
        for later in [0.0, 3_600, 86_400] {
            XCTAssertNil(SleepTimerPolicy.reconcile(
                state: &armed, remainingSeconds: &seconds, now: now.addingTimeInterval(later), isRecording: false,
                currentMediaTimeMs: 10_000_000, chapters: []))
        }
        XCTAssertEqual(armed, .armed(mode: .endOfItem, deadline: nil, chapterId: nil))
        XCTAssertNil(seconds, "no clock countdown is shown for End of Item")
    }

    func testEndOfItemWords() {
        let state = SleepTimerState.armed(mode: .endOfItem, deadline: nil, chapterId: nil)
        XCTAssertEqual(SleepTimerPolicy.endOfItemTitle(noun: .episode), "End of Episode")
        XCTAssertEqual(SleepTimerPolicy.endOfItemTitle(noun: .note), "End of Note")
        XCTAssertEqual(SleepTimerPolicy.description(state: state, remainingSeconds: nil, noun: .pdf), "End of PDF")
        let rows: [(SleepTimerPolicy.ItemTimeLeft, String, String)] = [
            (.init(mediaRemainingMs: 23 * 60_000 - 500), "23 min", "23 minutes"),
            (.init(mediaRemainingMs: 22 * 60_000 + 1), "23 min", "23 minutes"),
            (.init(mediaRemainingMs: 59_000), "<1 min", "under a minute"),
            (.init(mediaRemainingMs: 0), "<1 min", "under a minute"),
            (.init(mediaRemainingMs: 102 * 60_000), "102 min", "102 minutes"),
            (.init(seconds: 60, isEstimate: true), "about 1 min", "about 1 minute"),
            (.init(seconds: 12 * 60, isEstimate: true), "about 12 min", "about 12 minutes"),
            (.init(seconds: .nan, isEstimate: false), "<1 min", "under a minute"),
        ]
        for (left, text, spoken) in rows {
            XCTAssertEqual(left.text, text)
            XCTAssertEqual(left.spokenText, spoken)
            XCTAssertEqual(SleepTimerPolicy.description(state: state, remainingSeconds: nil, noun: .episode, itemRemaining: left), text)
            XCTAssertEqual(SleepTimerPolicy.compactButtonText(state: state, remainingSeconds: nil, noun: .episode, itemRemaining: left), text)
        }
        XCTAssertEqual(SleepTimerPolicy.compactButtonText(state: state, remainingSeconds: nil, noun: .episode), "End of Episode")
        XCTAssertEqual(SleepTimerPolicy.expiryConfirmation(mode: .endOfItem, noun: .episode), "Stopped at the end of the episode.")
        XCTAssertEqual(SleepTimerPolicy.expiryConfirmation(mode: .endOfItem, noun: .pdf), "Stopped at the end of the PDF.")
    }

    /// The time left at 1× and 1.5×, as the app passes it in: audio's milliseconds already at speed, text's estimate.
    func testEndOfItemTimeLeftFollowsTheSpeed() {
        let audioMs = 30 * 60_000
        XCTAssertEqual(SleepTimerPolicy.ItemTimeLeft(mediaRemainingMs: audioMs).text, "30 min")
        XCTAssertEqual(SleepTimerPolicy.ItemTimeLeft(mediaRemainingMs: Int(Double(audioMs) / 1.5)).text, "20 min")
        let atOne = try! XCTUnwrap(ListeningTimeEstimator.estimate(totalCharacters: 14 * 600, charactersHeard: 0, playbackSpeed: 1))
        let atOneAndHalf = try! XCTUnwrap(ListeningTimeEstimator.estimate(totalCharacters: 14 * 600, charactersHeard: 0, playbackSpeed: 1.5))
        XCTAssertEqual(SleepTimerPolicy.ItemTimeLeft(seconds: atOne.remainingSeconds, isEstimate: true).text, "about 10 min")
        XCTAssertEqual(SleepTimerPolicy.ItemTimeLeft(seconds: atOneAndHalf.remainingSeconds, isEstimate: true).text, "about 7 min")
    }

    func testExtendFromEndOfItemBecomesFifteenMinutes() {
        let state = SleepTimerPolicy.extend(.armed(mode: .endOfItem, deadline: nil, chapterId: nil), now: now)
        XCTAssertEqual(state, .armed(mode: .minutes15, deadline: now.addingTimeInterval(15 * 60), chapterId: nil))
    }

    func testQueueGate() {
        let rows: [(SleepTimerState, SleepTimerQueueGate, String)] = [
            (.inactive, .none, "no timer"),
            (.armed(mode: .endOfItem, deadline: nil, chapterId: nil), .stopHere(.endOfItem), "end of item"),
            (.armed(mode: .endOfChapter, deadline: nil, chapterId: "a"), .stopHere(.chapter), "end of chapter"),
            (.expiryDeferred(mode: .minutes30), .stopHere(.deferred), "deferred by a recording"),
            (.expiryDeferred(mode: .endOfItem), .stopHere(.deferred), "end of item deferred"),
            (.armed(mode: .minutes15, deadline: now.addingTimeInterval(1), chapterId: nil), .carryOn, "1 s before the deadline"),
            (.armed(mode: .minutes60, deadline: now.addingTimeInterval(3_000), chapterId: nil), .carryOn, "plenty left"),
            (.armed(mode: .minutes15, deadline: now, chapterId: nil), .stopHere(.expired), "at the deadline"),
            (.armed(mode: .minutes45, deadline: now.addingTimeInterval(-1), chapterId: nil), .stopHere(.expired), "after it"),
        ]
        for (state, expected, label) in rows {
            XCTAssertEqual(SleepTimerPolicy.queueGate(state: state, now: now), expected, label)
        }
    }
}

final class SleepTimerCompactButtonTextTests: XCTestCase {
    func testCompactButtonText() {
        let deadline = Date(timeIntervalSince1970: 2_000)
        let rows: [(SleepTimerState, Int?, String?, String)] = [
            (.inactive, nil, nil, "inactive"),
            (.inactive, 120, nil, "inactive with stale seconds"),
            (.armed(mode: .minutes15, deadline: deadline, chapterId: nil), 754, "12:34", "timed, time known"),
            (.armed(mode: .minutes60, deadline: deadline, chapterId: nil), 0, "0:00", "timed, at zero"),
            (.armed(mode: .minutes30, deadline: deadline, chapterId: nil), nil, nil, "timed, time unknown"),
            (.armed(mode: .endOfChapter, deadline: nil, chapterId: "a"), nil, "End of Chapter", "end of chapter"),
            (.expiryDeferred(mode: .minutes15), 0, "Pauses after recording", "deferred"),
            (.expiryDeferred(mode: .minutes15), nil, "Pauses after recording", "deferred, no seconds"),
        ]
        for (state, seconds, expected, label) in rows {
            XCTAssertEqual(SleepTimerPolicy.compactButtonText(state: state, remainingSeconds: seconds), expected, label)
        }
    }

    /// #5736 Design, Screens 1, 4 and 10: End of Chapter's row and readout show its time left; the moon chip keeps
    /// "End of Chapter" (audit on 04b621a found the minutes missing).
    func testEndOfChapterShowsItsTimeLeftInTheReadoutButNotOnTheChip() throws {
        let chapters = [("a", 0), ("b", 600_000), ("c", 1_200_000)].map {
            MediaTimelineChapter(id: $0.0, title: $0.0, startMs: $0.1, transcriptSegmentId: $0.0)
        }
        let left = try XCTUnwrap(SleepTimerPolicy.chapterTimeLeft(chapters: chapters, currentMediaTimeMs: 120_000, rate: 1.5))
        XCTAssertEqual(left.seconds, 320, accuracy: 0.001, "480 s of chapter at 1.5x")
        XCTAssertEqual(left.text, "6 min")
        XCTAssertEqual(SleepTimerPolicy.chapterTimeLeft(chapters: chapters, currentMediaTimeMs: 120_000, chapterId: "b", rate: 1)?.seconds,
                       1_080, "a running timer counts to its own chapter's end")
        XCTAssertNil(SleepTimerPolicy.chapterTimeLeft(chapters: chapters, currentMediaTimeMs: 1_300_000, rate: 1), "last chapter")
        let state = SleepTimerState.armed(mode: .endOfChapter, deadline: nil, chapterId: "a")
        XCTAssertEqual(SleepTimerPolicy.description(state: state, remainingSeconds: nil, chapterRemaining: left), "6 min")
        XCTAssertEqual(SleepTimerPolicy.description(state: state, remainingSeconds: nil), "End of Chapter")
        XCTAssertEqual(SleepTimerPolicy.compactButtonText(state: state, remainingSeconds: nil), "End of Chapter")
    }
}
