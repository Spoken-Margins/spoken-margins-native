import SessionKit
import XCTest

/// The Timeline rail's order: precise place, then provenance rank, then a conversation parent first, then id (#448, #473).
final class TimelineRailSortKeyTests: XCTestCase {
    func testOrdersBySourcePositionThenRank() {
        let keys = [
            TimelineRailSortKey(position: 60, rank: 0, id: "chapter-later"),
            TimelineRailSortKey(position: 25, rank: 2, id: "assistant"),
            TimelineRailSortKey(position: 25, rank: 1, id: "margin"),
            TimelineRailSortKey(position: 25, rank: 0, id: "chapter"),
        ]

        XCTAssertEqual(keys.sorted().map(\.id), ["chapter", "margin", "assistant", "chapter-later"])
    }

    func testPrecisePlaceBreaksTiesInsideOneRoundedPercent() {
        let keys = [
            TimelineRailSortKey(position: 25, rank: 0, id: "b", precisePosition: 25.4),
            TimelineRailSortKey(position: 25, rank: 0, id: "a", precisePosition: 25.1),
        ]

        XCTAssertEqual(keys.sorted().map(\.id), ["a", "b"])
    }

    func testConversationFollowsItsParentAtOnePlace() {
        // A reply takes its parent's precise place, so thread order, not the id, decides between them.
        let keys = [
            TimelineRailSortKey(position: 30, rank: 1, threadOrder: 2, id: "a-reply", precisePosition: 30.0),
            TimelineRailSortKey(position: 30, rank: 1, threadOrder: 1, id: "z-parent", precisePosition: 30.0),
            TimelineRailSortKey(position: 30, rank: 1, threadOrder: 0, id: "elsewhere", precisePosition: 30.0),
        ]

        XCTAssertEqual(keys.sorted().map(\.id), ["elsewhere", "z-parent", "a-reply"])
    }

    func testNonFinitePreciseFallsBackToRoundedPosition() {
        let key = TimelineRailSortKey(position: 10, rank: 0, id: "x", precisePosition: .nan)
        XCTAssertNil(key.precisePosition)
    }

    /// #6892: a 44:46 episode with 15 publisher chapters and a 45,248-character transcript.
    func testPublisherChapterHeadersSortByTheirTimeAmongMarginsSortedByTime() {
        let duration = 2_686_000
        let starts = [0, 274, 477, 687, 875, 969, 1012, 1266, 1425, 1493, 1769, 2085, 2166, 2250, 2342].map { $0 * 1000 }
        let headers = starts.enumerated().map { index, start in
            TimelineRailSortKey(position: start * 100 / duration, rank: 0, id: "c\(index)",
                                precisePosition: TimelineRailSortKey.chapterPercent(
                                    id: "ch-publisher-embeddedAudio-\(index)", startChar: index, sourceLength: 45_248,
                                    exactStartMs: start, durationMs: duration, isAudio: true))
        }
        // Early, the first second of a chapter, the middle and the end, each with the chapter it was made in.
        for (time, chapter) in [(12_000, 0), (44_000, 0), (477_000, 2), (1_300_000, 7), (2_600_000, 14)] {
            let margin = TimelineRailSortKey(position: time * 100 / duration, rank: 1, id: "m",
                                             precisePosition: TimelineRailSortKey.percent(position: time, length: duration))
            XCTAssertEqual((headers + [margin]).sorted().firstIndex(of: margin), chapter + 1, "\(time) ms")
        }
    }

    func testChapterPercentNeverReadsAPublisherIndexAsACharacter() {
        let publisher = "ch-publisher-embeddedAudio-002"
        func place(_ id: String, exact: Int?, duration: Int?, isAudio: Bool) -> Double? {
            TimelineRailSortKey.chapterPercent(id: id, startChar: 20, sourceLength: 200, exactStartMs: exact,
                                               durationMs: duration, isAudio: isAudio)
        }
        XCTAssertEqual(place(publisher, exact: 30_000, duration: 60_000, isAudio: false), 50)
        XCTAssertNil(place(publisher, exact: nil, duration: 60_000, isAudio: true))
        XCTAssertNil(place(publisher, exact: 30_000, duration: nil, isAudio: true))
        XCTAssertEqual(place("scene", exact: 30_000, duration: 60_000, isAudio: true), 50)
        XCTAssertEqual(place("scene", exact: 30_000, duration: 60_000, isAudio: false), 10, "text keeps its character")
    }

    /// #6892's other readers: a Margin placed only in an episode's transcript named the last chapter.
    func testAPublisherChapterIndexNamesNoChapterForATextPlace() {
        let chapters = [Chapter(id: "ch-publisher-embeddedAudio-001", title: "Intro", startChar: 0, endChar: 1, percent: 0),
                        Chapter(id: "ch-publisher-embeddedAudio-002", title: "Post Show", startChar: 1, endChar: 2, percent: 87)]
        XCTAssertEqual(StopCues.textPlace(startChar: 500, textLength: 1_000, chapters: chapters), "50%")
        XCTAssertNil(MarginPlaceIndex(chapters: chapters).chapterName(atChar: 500))
        let ownChapter = [Chapter(id: "c1", title: "Pricing", startChar: 100, endChar: 900, percent: 10)]
        XCTAssertEqual(StopCues.textPlace(startChar: 500, textLength: 1_000, chapters: ownChapter), "Pricing · 50%")
        XCTAssertEqual(MarginPlaceIndex(chapters: ownChapter).chapterName(atChar: 500), "Pricing")
    }
}
