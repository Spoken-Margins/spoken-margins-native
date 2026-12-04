import Foundation
import SessionKitFeeds
import SessionKitTestInputs
import XCTest

/// #5715: an episode added from Following got no show-notes chapters, because its stored summary is the feed's
/// description flattened to one line and the chapter reader matched one timestamp per line. The fixture is the
/// real Dwarkesh Podcast item Cole hit on 2026-12-02, fetched from the real feed and not edited.
final class InlineDescriptionChapterTests: XCTestCase {
    private static let fixture = TestInputs.packageURL("Tests/SessionKitCoreTests/Fixtures/dwarkesh-2026-12-02-feed-item.xml")

    private static let expected: [(String, Int)] = [
        ("Intro", 0),
        ("Too dangerous for the public, too dangerous for RSI", 66_000),
        ("By default, the gap between the best internal and external models will increase", 242_000),
        ("The real world is the only alignment eval we have", 415_000),
        ("The public can't wake up to models it never sees", 688_000),
        ("Labs should be utilities, not everything companies built on superintelligences no one else has access to", 891_000),
        ("Guaranteed access to superintelligence lowers the stakes of the race", 1_247_000),
        ("Labs can take unilateral actions to close the internal-external gap", 1_347_000),
    ]

    private func realItem() throws -> ParsedFeedItem {
        let items = try FeedParser().parse(data: Data(contentsOf: Self.fixture)).items
        XCTAssertEqual(items.count, 1)
        return try XCTUnwrap(items.first)
    }

    /// The text Following stores and the import hands to the chapter reader (`feedEntry.summary`).
    func testTheFollowedEntrysOneLineSummaryGivesEveryChapter() throws {
        let summary = try XCTUnwrap(realItem().summary)
        XCTAssertFalse(summary.contains("\n"), "FeedParser stores the description on one line; this test is about that line")
        let chapters = try XCTUnwrap(TimestampedDescriptionChapterParser.parse(summary)).chapters
        XCTAssertEqual(chapters.count, 9)
        for (index, (title, startMs)) in Self.expected.enumerated() {
            XCTAssertEqual(chapters[index].title, title)
            XCTAssertEqual(chapters[index].startMs, startMs)
        }
        XCTAssertEqual(chapters[8].startMs, 1_425_000)
        XCTAssertTrue(chapters[8].title.hasPrefix("Lawmakers should encourage, not block, deployment"))
    }

    /// The feed's own HTML, as the link resolver reads it: the first chapter shares its paragraph with the essay link.
    func testTheRawDescriptionGivesTheSameChaptersIncludingTheIntro() throws {
        let xml = try String(contentsOf: Self.fixture, encoding: .utf8)
        let start = try XCTUnwrap(xml.range(of: "<description><![CDATA["))
        let end = try XCTUnwrap(xml.range(of: "]]></description>"))
        let html = String(xml[start.upperBound..<end.lowerBound])
        let chapters = try XCTUnwrap(TimestampedDescriptionChapterParser.parse(html)).chapters
        XCTAssertEqual(chapters.map(\.startMs), Self.expected.map(\.1) + [1_425_000])
        XCTAssertEqual(chapters.first?.title, "Intro")
        XCTAssertEqual(chapters.last?.title, "Lawmakers should encourage, not block, deployment")
    }

    /// Neighbouring inputs: inline forms that must split, and prose that must not become chapters.
    func testInlineFormsAndProseNeighbours() throws {
        let rows: [(String, [Int]?)] = [
            ("(00:00) – Opening (12:30) – Discussion", [0, 750_000]),
            ("[00:00] Opening [12:30] Discussion [1:02:03] Close", [0, 750_000, 3_723_000]),
            ("00:00 - Opening 12:30 - Discussion", [0, 750_000]),
            ("Notes: 00:00 — Opening 05:00 — Middle 1:00:00 — End", [0, 300_000, 3_600_000]),
            ("(00:00:00)\u{2013}Intro (00:01:06)\u{2013}Next", [0, 66_000]),
            ("  (00:00) | Opening   (12:30) | Discussion  ", [0, 750_000]),
            ("Released at 12:30 on Tuesday, recorded at 09:15 in London.", nil),
            ("The match ran 2:1 and then 3:2 after extra time.", nil),
            ("Call 10:30 or 11:45 to book.", nil),
            ("We met (10:30) and again (11:45) later.", nil),
            ("Open 10:30-11:45 daily, closed 12:00-13:00.", nil),
            ("Recorded 9:30 - 11:00 in London, then (14:00) – (15:30) in Paris.", nil),
            ("00:00 - Opening\n12:00 - Why 9:30 - 5 jobs are dying", [0, 720_000]),
            ("00:00 - 05:00 - Intro\n05:00 - 10:00 - Body", [0, 300_000]),
            ("(00:00) – Only one chapter on this line", nil),
            ("", nil),
        ]
        for (input, expected) in rows {
            XCTAssertEqual(TimestampedDescriptionChapterParser.parse(input)?.chapters.map(\.startMs), expected, input)
        }
    }
}
