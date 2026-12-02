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

    /// The item holds only the open session's Margins; a Margin from an earlier listen of the same episode is on the
    /// Margins list, so the reading view passes the list's own Margins and it is placed by its time, not under
    /// "Not placed yet" (Test Desk on #5717: own Margins at 1:12 and 3:20 showed there after "Episode first").
    func testOwnMarginsFromAnEarlierListenArePlacedByTheirTime() {
        var episode = ItemDetailState()
        episode.mediaDurationMs = 30 * minute
        episode.interjections = [] // a new listen began; the earlier session's Margin is not here
        let earlier = Interjection(
            id: "mine-1", itemId: "item", sessionId: "session-0", targetType: .item, targetId: "item",
            createdAt: base, roughPercent: 4,
            anchor: Anchor(anchorType: .media, startChar: 0, endChar: 0, anchorBefore: "", anchorAfter: "", mediaTimeMs: 72_000),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: nil,
            cleanedTranscript: nil, displayText: "A written Margin", status: "active")
        let threads = MarginsTabList.threads([row("mine-1", own: true)])
        let without = MarginsReadingSections.build(notebook: ItemNotebook.build(item: episode), threads: threads, end: 30 * minute)
        XCTAssertEqual(without.map(\.title), ["Not placed yet"], "the item alone does not hold it")
        let with = MarginsReadingSections.build(
            notebook: ItemNotebook.build(item: episode, ownMargins: [earlier]), threads: threads, end: 30 * minute)
        XCTAssertEqual(with.map(\.kind), [.span])
        XCTAssertEqual(with.first?.threads.map(\.root.row.id), ["local-session-1::mine-1"])
    }

    // MARK: "Read all N"

    /// The Margins tab's "Read all N" is counted without building threads; it must equal the rows the reading view lists
    /// for each item (`MarginsControlCenter.rows`, as `MarginsTabSource` builds them): replies, a deleted friend's layer,
    /// a Margin no longer active, and the same Margin ids on another item all counted as the reading view counts them.
    func testReadAllCountsEqualTheReadingViewsRows() {
        let itemA = UITestingLaunchSeed.podcastItemId
        let itemB = "item-other"
        var own = MarginsControlCenterFixture.ownMargins(createdAt: base) { "voice/\($0).m4a" }
        // The same Margins on another item, from another pass, one of them removed.
        var copies = own.map { margin -> Interjection in
            var copy = margin
            copy.itemId = itemB
            copy.sessionId = "session-\(itemB)"
            return copy
        }
        copies[0].status = "deleted"
        own[own.count - 1].status = "deleted"
        let localMargins = own + copies + [own[0]] // a Margin read twice counts once
        var layers = MarginsControlCenterFixture.layers(importedAt: base)
        layers[1].deletedAt = base // Rae's layer is in Recently Deleted
        var otherLayer = layers[0]
        otherLayer.itemId = itemB // Sam's layer, as a copy imported onto the other item
        let friends = layers.flatMap { MarginsControlCenterFixture.friendMargins(layerId: $0.id, createdAt: base) { "voice/\($0).m4a" } }
        let byLayer = Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0) })
        var shared = friends.map { (layer: byLayer[$0.layerId]!, margin: $0) }
        shared += friends.filter { $0.layerId == otherLayer.id }.map { (layer: otherLayer, margin: $0) }

        func readingViewRows(_ itemId: String) -> Int {
            let ownRows = localMargins.filter { $0.itemId == itemId && $0.status == "active" }
            let sharedRows = shared.filter { $0.layer.itemId == itemId && $0.layer.deletedAt == nil }
            var itemLayers: [ImportedCommentaryLayer] = []
            for row in sharedRows where !itemLayers.contains(where: { $0.id == row.layer.id }) { itemLayers.append(row.layer) }
            return MarginsControlCenter.rows(
                itemId: itemId, localMargins: ownRows, layers: itemLayers, importedMargins: sharedRows.map(\.margin)).count
        }

        let counts = MarginsReadingSections.readingCounts(itemIds: [itemA, itemB, "item-empty"], localMargins: localMargins, shared: shared)
        XCTAssertEqual(counts[itemA], readingViewRows(itemA))
        XCTAssertEqual(counts[itemB], readingViewRows(itemB))
        XCTAssertEqual(counts["item-empty"], 0)
        XCTAssertGreaterThan(readingViewRows(itemA), 0)
        XCTAssertGreaterThan(readingViewRows(itemB), 0)
        XCTAssertEqual(MarginsReadingSections.readingCounts(itemIds: [], localMargins: localMargins, shared: shared), [:])
    }
}
