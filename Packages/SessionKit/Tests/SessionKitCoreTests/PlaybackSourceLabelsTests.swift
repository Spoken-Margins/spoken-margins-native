import Foundation
import XCTest
@testable import SessionKit

final class PlaybackSourceLabelsTests: XCTestCase {
    func testChapterRowUsesSourceWhenThereIsNoChapter() {
        for chapter: String? in [nil, "", " \n\t", "\u{00a0}"] {
            XCTAssertEqual(PlaybackSourceLabels.chapterTitle(chapter, sourceTitle: "  The source  "), "The source")
        }
        XCTAssertEqual(PlaybackSourceLabels.chapterTitle("Chapter two", sourceTitle: "The source"), "Chapter two")
        XCTAssertEqual(PlaybackSourceLabels.chapterTitle("  Chapter two\n", sourceTitle: "The source"), "Chapter two")
        XCTAssertEqual(PlaybackSourceLabels.chapterTitle(nil, sourceTitle: " \n"), "Current source")
    }

    func testChapterLabelsPreserveWordsPunctuationAndUnicode() {
        for title in ["Case Matters", "Wait—why?", "Cafe\u{0301} ☕", String(repeating: "A", count: 4_000)] {
            XCTAssertEqual(PlaybackSourceLabels.chapterTitle(title, sourceTitle: "Other"), title)
            XCTAssertEqual(PlaybackSourceLabels.chapterTitle(nil, sourceTitle: title), title)
        }
    }

    func testSleepTagIsAbsentOnlyWhenInactive() {
        XCTAssertNil(PlaybackSourceLabels.sleepTag(state: .inactive, remainingSeconds: 700))
        XCTAssertEqual(PlaybackSourceLabels.sleepTag(state: .armed(mode: .minutes15, deadline: nil, chapterId: nil), remainingSeconds: nil), "Sleep timer on")
        XCTAssertEqual(PlaybackSourceLabels.sleepTag(state: .armed(mode: .endOfChapter, deadline: nil, chapterId: "chapter"), remainingSeconds: 700), "Sleep at chapter end")
        XCTAssertEqual(PlaybackSourceLabels.sleepTag(state: .expiryDeferred(mode: .minutes15), remainingSeconds: 0), "Sleep after recording")
        // End of Item names the item the way the listener does (#5736).
        let endOfItem = SleepTimerState.armed(mode: .endOfItem, deadline: nil, chapterId: nil)
        XCTAssertEqual(PlaybackSourceLabels.sleepTag(state: endOfItem, remainingSeconds: nil, noun: .episode), "Sleep at episode end")
        XCTAssertEqual(PlaybackSourceLabels.sleepTag(state: endOfItem, remainingSeconds: 700, noun: .pdf), "Sleep at PDF end")
        XCTAssertEqual(PlaybackSourceLabels.sleepTag(state: endOfItem, remainingSeconds: nil, noun: .note), "Sleep at note end")
    }

    func testSleepMinutesRoundUpWithoutShowingZeroOrOverflowing() {
        let armed = SleepTimerState.armed(mode: .minutes15, deadline: nil, chapterId: nil)
        for (seconds, text) in [(-1, "Sleep 1m"), (0, "Sleep 1m"), (1, "Sleep 1m"), (59, "Sleep 1m"), (60, "Sleep 1m"), (61, "Sleep 2m"), (720, "Sleep 12m"), (721, "Sleep 13m")] {
            XCTAssertEqual(PlaybackSourceLabels.sleepTag(state: armed, remainingSeconds: seconds), text)
        }
        XCTAssertEqual(PlaybackSourceLabels.sleepTag(state: armed, remainingSeconds: Int.max), "Sleep \(Int.max / 60 + 1)m")
    }

    func testPreparedAudioIsLabelledForTextSourcesOnly() {
        for (fraction, label): (Double, String) in [(0, "Prepared audio: 0%"), (0.659, "Prepared audio: 65%"), (0.999, "Prepared audio: 99%"), (1, "Prepared audio: 100%"), (-0.5, "Prepared audio: 0%"), (2, "Prepared audio: 100%")] {
            XCTAssertEqual(PlaybackSourceLabels.preparedAudio(fraction: fraction, isNativeAudio: false), label)
            XCTAssertNil(PlaybackSourceLabels.preparedAudio(fraction: fraction, isNativeAudio: true))
        }
    }

    func testUnknownOrInvalidPreparationHasNoInventedPercentage() {
        for fraction: Double? in [nil, .nan, .infinity, -.infinity] {
            XCTAssertNil(PlaybackSourceLabels.preparedAudio(fraction: fraction, isNativeAudio: false))
        }
    }

    /// #5490: in the landscape split the item's title heads the column right above the Skim row, so a chapterless item's
    /// row leaves the title out instead of repeating it. Neighbouring inputs: empty, whitespace, the same title, a chapter.
    func testTheChapterRowLeavesOutATitleShownRightAboveIt() {
        let rows: [(String?, String, String?)] = [
            (nil, "An article", nil),
            ("", "An article", nil),
            ("  \n", "An article", nil),
            ("An article", "An article", nil),
            (" An article ", "An article", nil),
            ("Part two", "An article", "Part two"),
            ("  Part two ", "An article", "Part two"),
        ]
        for (chapter, source, expected) in rows {
            XCTAssertEqual(PlaybackSourceLabels.chapterRowTitle(chapter, sourceTitle: source, sourceTitleShownAbove: true),
                           expected, "chapter \(String(describing: chapter))")
            XCTAssertEqual(PlaybackSourceLabels.chapterRowTitle(chapter, sourceTitle: source, sourceTitleShownAbove: false),
                           PlaybackSourceLabels.chapterTitle(chapter, sourceTitle: source),
                           "without the title above, chapter \(String(describing: chapter))")
        }
    }

    /// #7146: a chapterless item's chapter line is its own title, so the Lock Screen card said it twice.
    func testASecondLineThatOnlySaysTheTitleAgainIsARepeat() {
        let rows: [(String?, String?, Bool)] = [
            ("An article", "An article", true),
            ("20261229140355", "20261229140355", true),
            (" An  article\n", "An article", true),
            ("AN ARTICLE", "An article", true),
            ("It begins here", "It begins here.", true),
            ("Cafe\u{301}", "Caf\u{E9}", true),
            ("Part two", "An article", false),
            ("An article, part two", "An article", false),
            ("An article", "An article, part two", false),
            (nil, "An article", false),
            (nil, nil, false),
            ("", "", false),
            ("...", "", false),
        ]
        for (chapter, title, repeats) in rows {
            XCTAssertEqual(PlaybackSourceLabels.repeatsTitle(chapter, title: title), repeats,
                           "chapter \(String(describing: chapter)), title \(String(describing: title))")
        }
    }
}
