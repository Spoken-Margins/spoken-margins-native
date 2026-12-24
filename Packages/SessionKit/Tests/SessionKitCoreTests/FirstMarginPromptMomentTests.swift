import XCTest
@testable import SessionKit

/// #5602: the first-Margin prompt waits for the first natural pause in what the listener picked.
final class FirstMarginPromptMomentTests: XCTestCase {
    typealias Moment = FirstMarginPromptMoment

    // MARK: Text

    func testTextIsDueOnceThePlayheadReachesTheSecondParagraph() throws {
        let text = "Welcome to Spoken Margins\n\nSpoken Margins reads to you. Say a thought.\n\nStart with the map."
        let firstBreak = try XCTUnwrap(Moment.firstParagraphBreak(in: text))
        XCTAssertEqual(Array(text)[firstBreak], "S")
        XCTAssertTrue(String(Array(text)[firstBreak...]).hasPrefix("Start with the map."), "the title line is not the first paragraph")
        XCTAssertFalse(Moment.isDue(.text(start: 0, firstBreak: firstBreak), isFinished: false))
        XCTAssertFalse(Moment.isDue(.text(start: firstBreak - 1, firstBreak: firstBreak), isFinished: false))
        XCTAssertTrue(Moment.isDue(.text(start: firstBreak, firstBreak: firstBreak), isFinished: false))
    }

    func testASeekPastTheBreakIsDueAtOnce() {
        XCTAssertTrue(Moment.isDue(.text(start: 5_000, firstBreak: 40), isFinished: false))
    }

    func testOneParagraphIsDueOnlyAtTheEnd() {
        let text = "Just one paragraph. It goes on."
        XCTAssertNil(Moment.firstParagraphBreak(in: text))
        XCTAssertNil(Moment.firstParagraphBreak(in: text + "\n\n  \n"), "trailing blank lines are not a second paragraph")
        XCTAssertFalse(Moment.isDue(.text(start: 20, firstBreak: nil), isFinished: false))
        XCTAssertTrue(Moment.isDue(.text(start: 20, firstBreak: nil), isFinished: true))
    }

    func testParagraphBreakTableOfNeighbouringInputs() {
        let rows: [(String, String, String?)] = [
            ("empty", "", nil),
            ("whitespace only", " \n\n \n", nil),
            ("no title", "First. Second.\nNext.", "Next."),
            ("single newline", "First.\nNext.", "Next."),
            ("closing quote", "He said \u{201C}stop.\u{201D}\n\nNext.", "Next."),
            ("question", "Why?\nNext.", "Next."),
            ("colon", "Three things:\n- one", "- one"),
            ("ellipsis", "And then\u{2026}\nNext.", "Next."),
            ("two title lines", "Title\nSubtitle\n\nBody here.\n\nNext.", "Next."),
            ("crlf", "Body here.\r\nNext.", "Next."),
            ("unicode before break", "Caf\u{00E9} is open.\nNext.", "Next."),
            ("no sentence end anywhere", "A list\nof lines\nwith none", nil),
        ]
        for (name, text, expected) in rows {
            let found = Moment.firstParagraphBreak(in: text).map { String(Array(text)[$0...]) }
            XCTAssertEqual(found.map { String($0.prefix(expected?.count ?? 0)) }, expected, name)
        }
    }

    // MARK: Audio

    func testAChapterWithinFiveMinutesIsTheMoment() {
        let chapters = [0, 90_000, 400_000]
        XCTAssertFalse(Moment.isDue(.media(positionMs: 89_999, chapterStartsMs: chapters), isFinished: false))
        XCTAssertTrue(Moment.isDue(.media(positionMs: 90_000, chapterStartsMs: chapters), isFinished: false))
    }

    func testAChapterAfterFiveMinutesFallsBackToAMinuteOfListening() {
        let chapters = [0, 400_000]
        XCTAssertFalse(Moment.isDue(.media(positionMs: 59_000, chapterStartsMs: chapters), isFinished: false))
        XCTAssertTrue(Moment.isDue(.media(positionMs: 60_000, chapterStartsMs: chapters), isFinished: false))
    }

    func testNoChaptersMeansSixtySeconds() {
        XCTAssertFalse(Moment.isDue(.media(positionMs: 30_000, chapterStartsMs: []), isFinished: false))
        XCTAssertTrue(Moment.isDue(.media(positionMs: 61_000, chapterStartsMs: []), isFinished: false))
    }

    func testAnItemThatEndsBeforeAnyBreakIsDueAtTheEnd() {
        XCTAssertTrue(Moment.isDue(.media(positionMs: 20_000, chapterStartsMs: []), isFinished: true))
        XCTAssertFalse(Moment.isDue(.media(positionMs: nil, chapterStartsMs: []), isFinished: false))
    }

    // MARK: Placement (#5694)

    func testATextSceneKeepsThePromptOutOfWhatFollowScrolls() {
        // Reading follow scrolls the page to the playing sentence; a card inside the page went with it.
        XCTAssertEqual(FirstMarginPromptPlacement.choose(for: .text), .pinnedAbovePage, "articles, PDFs, the tour")
        XCTAssertEqual(FirstMarginPromptPlacement.choose(for: .noteWords), .pinnedAbovePage, "a spoken note's words follow too")
    }

    func testAudioKeepsThePromptInThePageAsBefore() {
        XCTAssertEqual(FirstMarginPromptPlacement.choose(for: .audio), .inPage)
        XCTAssertEqual(FirstMarginPromptPlacement.choose(for: .noteNoWords), .inPage)
        XCTAssertEqual(FirstMarginPromptPlacement.choose(for: .noteLoading), .inPage)
    }
}
