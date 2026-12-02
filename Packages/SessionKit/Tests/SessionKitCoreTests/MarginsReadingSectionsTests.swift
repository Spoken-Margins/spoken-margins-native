import XCTest
@testable import SessionKit

/// The reading view's page (#5685): the Margins tab's threads under the item notebook's headings.
final class MarginsReadingSectionsTests: XCTestCase {
    private let minute = 60_000
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    private func row(
        _ id: String, own: Bool = false, name: String = "Sam", depth: Int = 0, hearing: MarginsControlCenter.Hearing? = nil
    ) -> MarginsControlCenter.Row {
        MarginsControlCenter.Row(
            reference: own ? .local("session-1::\(id)") : .imported(id), depth: depth, senderLabel: own ? "You" : name,
            hearing: hearing ?? (own ? .yours : .unheard), words: .text("Words of \(id)"), leadIn: nil, timeMs: nil,
            isStarred: false, note: nil)
    }

    private func entry(_ id: String, own: Bool = false, at position: Int?) -> ItemNotebook.Entry {
        ItemNotebook.Entry(marginID: id, origin: own ? .own : .shared(senderName: "Sam"), position: position,
                           isApproximate: false, createdAt: base)
    }

    private func section(
        _ id: String, _ kind: ItemNotebook.Section.Kind, start: Int?, _ entries: [ItemNotebook.Entry]
    ) -> ItemNotebook.Section {
        ItemNotebook.Section(id: id, kind: kind, title: id.capitalized, summary: nil, start: start, entries: entries)
    }

    /// Threads go under the heading of their first Margin, in source order, with every reply kept under it; empty
    /// headings are left off, and "Not placed yet" comes last.
    func testThreadsSitUnderTheHeadingOfTheirFirstMargin() {
        let notebook = ItemNotebook(sections: [
            section("cold open", .chapter, start: 0, [entry("sam-1", at: 2 * minute), entry("mine-1", own: true, at: 5 * minute)]),
            section("empty", .chapter, start: 10 * minute, []),
            section("the deal", .chapter, start: 20 * minute, [entry("mine-2", own: true, at: 25 * minute), entry("sam-reply", at: 26 * minute)]),
            section("not-placed-yet", .notPlacedYet, start: nil, [entry("lost", at: nil)]),
        ])
        // Thread order from the list: a thread by its first Margin; the reply sits under mine-1 although it was placed later.
        let rows = [
            row("mine-1", own: true), row("sam-reply", depth: 1), row("lost"), row("mine-2", own: true), row("sam-1"),
            row("ai-reply-margin", own: true),
        ]
        let sections = MarginsReadingSections.build(
            notebook: notebook, threads: MarginsTabList.threads(rows), unit: .media, end: 30 * minute)
        XCTAssertEqual(sections.map(\.title), ["Cold Open", "The Deal", "Not placed yet"])
        XCTAssertEqual(sections.map { $0.threads.map(\.root.row.id) }, [
            ["imported-sam-1", "local-session-1::mine-1"],
            ["local-session-1::mine-2"],
            ["imported-lost", "local-session-1::ai-reply-margin"],
        ])
        XCTAssertEqual(sections[0].threads[1].entries.map(\.row.id), ["local-session-1::mine-1", "imported-sam-reply"],
                       "a reply stays with what it answers")
        XCTAssertEqual(sections[0].range, "0:00–10:00")
        XCTAssertEqual(sections[1].range, "20:00–30:00", "the last heading runs to the end")
        XCTAssertNil(sections[2].range)
        XCTAssertEqual(sections.flatMap { $0.threads.flatMap(\.entries) }.count, rows.count, "no Margin is left off the page")
    }

    func testSpansAndTheEndKeepTheirTitlesAsTheirRange() {
        let notebook = ItemNotebook(sections: [
            section("span-0", .span, start: 0, [entry("a", at: minute)]),
            section("at-the-end", .atTheEnd, start: nil, [entry("b", at: 30 * minute)]),
        ])
        let sections = MarginsReadingSections.build(notebook: notebook, threads: MarginsTabList.threads([row("b"), row("a")]))
        XCTAssertEqual(sections.map(\.kind), [.span, .atTheEnd])
        XCTAssertEqual(sections.map(\.range), [nil, nil])
    }

    func testATextChapterSaysWhichParagraphsItHolds() {
        let starts = [0, 100, 200, 300, 400, 500, 600]
        let notebook = ItemNotebook(sections: [
            section("why", .chapter, start: 0, [entry("a", at: 150)]),
            section("tools", .chapter, start: 300, [entry("b", at: 350)]),
            section("last", .chapter, start: 600, [entry("c", at: 610)]),
        ])
        let sections = MarginsReadingSections.build(
            notebook: notebook, threads: MarginsTabList.threads([row("a"), row("b"), row("c")]), unit: .text, end: 700,
            paragraphStarts: starts)
        XCTAssertEqual(sections.map(\.range), ["Paragraphs 1–3", "Paragraphs 4–6", "Paragraph 7"])
        XCTAssertNil(MarginsReadingSections.build(
            notebook: notebook, threads: MarginsTabList.threads([row("a")]), unit: .text)[0].range, "no paragraphs known")
    }

    func testOwnRowsFindTheirNotebookEntryByTheirIdInsideTheSession() {
        XCTAssertEqual(MarginsReadingSections.notebookId(for: row("abc", own: true)), "abc")
        XCTAssertEqual(MarginsReadingSections.notebookId(for: row("abc")), "abc")
        let nested = MarginsControlCenter.Row(
            reference: .local("a::b::c"), depth: 0, senderLabel: "You", hearing: .yours, words: .coming, leadIn: nil,
            timeMs: nil, isStarred: false, note: nil)
        XCTAssertEqual(MarginsReadingSections.notebookId(for: nested), "c")
    }

    /// Builder answer 12.
    func testTheEyebrowCountsAndSaysWhoTheyAreFrom() {
        let table: [([MarginsControlCenter.Row], String)] = [
            ([row("a", own: true)], "1 MARGIN · FROM YOU"),
            ([row("a"), row("b")], "2 MARGINS · FROM SAM"),
            ([row("a", own: true), row("b"), row("c", depth: 1)], "3 MARGINS · FROM YOU AND SAM"),
            ([row("a"), row("b", name: "Priya")], "2 MARGINS · FROM FRIENDS"),
            ([row("a", own: true), row("b"), row("c", name: "Priya")], "3 MARGINS · FROM YOU AND FRIENDS"),
            ([row("a", name: "Zoë")], "1 MARGIN · FROM ZOË"),
            ([row("a", name: "")], "1 MARGIN · FROM A FRIEND"),
            ([], "0 MARGINS"),
        ]
        for (rows, expected) in table {
            XCTAssertEqual(MarginsReadingSections.eyebrow(rows), expected)
        }
    }

    func testTheReadAllRowsSayHowManyMore() {
        XCTAssertEqual(MarginsReadingSections.itemScreenReadAllTitle(total: 9), "6 more · Read all 9 ›")
        XCTAssertEqual(MarginsReadingSections.itemScreenReadAllTitle(total: 4), "1 more · Read all 4 ›")
        XCTAssertEqual(MarginsReadingSections.itemScreenReadAllTitle(total: 3), "Read in full ›")
        XCTAssertEqual(MarginsReadingSections.itemScreenReadAllTitle(total: 1), "Read in full ›")
        XCTAssertEqual(MarginsReadingSections.tabReadAllTitle(total: 9), "Read all 9 ›")
    }

    func testAFriendsRowSaysWhoAndWhere() {
        XCTAssertEqual(MarginsReadingSections.friendPlaceLine(name: "Sam", timeMs: 522_000, placeText: nil), "Sam · 8:42")
        XCTAssertEqual(MarginsReadingSections.friendPlaceLine(name: "Sam", timeMs: 3_725_000, placeText: nil), "Sam · 1:02:05")
        XCTAssertEqual(MarginsReadingSections.friendPlaceLine(name: "Sam", timeMs: nil, placeText: "Paragraph 4"), "Sam · Paragraph 4")
        XCTAssertEqual(MarginsReadingSections.friendPlaceLine(name: "Sam", timeMs: nil, placeText: ""), "Sam")
    }

    func testAnItemsNotebookUsesItsUnitAndParagraphs() {
        var episode = ItemDetailState()
        episode.mediaDurationMs = 30 * minute
        XCTAssertEqual(ItemNotebook.readingUnit(episode), .media)
        var article = ItemDetailState()
        article.text = "First paragraph.\n\nSecond.\nThird."
        XCTAssertEqual(ItemNotebook.readingUnit(article), .text)
        XCTAssertEqual(ItemNotebook.paragraphStarts(article.text), [0, 18, 26])
        XCTAssertEqual(ItemNotebook.build(item: article).sections, [], "no Margins, no sections")
    }
}
