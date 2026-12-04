import XCTest
@testable import SessionKit

/// The reading view on a written-over item (#5523): a moved Margin sits at its new place, and one whose passage is no
/// longer in the text comes after every other section (the Design: it "sorts last in the item's lists").
final class DraftReadingOrderTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_790_000_000)

    /// 25 paragraphs, so the notebook makes 10-paragraph spans.
    private let text = (1...25).map { "Paragraph \($0) of the essay, with some words in it." }.joined(separator: "\n")

    private func margin(_ id: String, at char: Int, roughPercent: Int) -> Interjection {
        Interjection(
            id: id, itemId: "item", sessionId: "session-1", targetType: .item, targetId: "item",
            createdAt: base, roughPercent: roughPercent,
            anchor: Anchor(anchorType: .text, startChar: char, endChar: char + 5, anchorBefore: "", anchorAfter: "Paragraph"),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: nil,
            cleanedTranscript: nil, displayText: "Margin \(id)", status: "active")
    }

    private func row(_ id: String, own: Bool = true) -> MarginsControlCenter.Row {
        MarginsControlCenter.Row(
            reference: own ? .local("session-1::\(id)") : .imported(id), depth: 0, senderLabel: own ? "You" : "Sam",
            hearing: own ? .yours : .unheard, words: .text("Words of \(id)"), leadIn: nil, timeMs: nil,
            isStarred: false, note: nil)
    }

    private func item(_ margins: [Interjection]) -> ItemDetailState {
        var item = ItemDetailState()
        item.text = text
        item.interjections = margins
        return item
    }

    private func sections(drafts: DraftDetail) -> [MarginsReadingSections.Section] {
        let starts = ItemNotebook.paragraphStarts(text)
        let margins = [
            margin("first", at: starts[0], roughPercent: 0),
            margin("gone", at: starts[1], roughPercent: 4),
            margin("moved", at: starts[2], roughPercent: 8),
            margin("middle", at: starts[12], roughPercent: 48),
        ]
        let rows = ["first", "gone", "moved", "middle"].map { row($0) }
        return MarginsReadingSections.build(
            notebook: ItemNotebook.build(item: item(margins), drafts: drafts), threads: MarginsTabList.threads(rows),
            unit: .text, end: text.count, paragraphStarts: starts, drafts: drafts)
    }

    private func ids(_ sections: [MarginsReadingSections.Section]) -> [[String]] {
        sections.map { $0.threads.map { MarginsReadingSections.notebookId(for: $0.root.row) } }
    }

    func testAMissingPassageComesLastAndAMovedOneSitsAtItsNewPlace() {
        let starts = ItemNotebook.paragraphStarts(text)
        var drafts = DraftDetail()
        drafts.textCharacterCount = text.count
        drafts.placements = ["gone": .missing, "moved": .moved(offset: starts[22])]

        let placed = sections(drafts: drafts)
        XCTAssertEqual(placed.map(\.title), ["Paragraphs 1–10", "Paragraphs 11–20", "Paragraphs 21–25", "Passage not in this text"])
        XCTAssertEqual(ids(placed), [["first"], ["middle"], ["moved"], ["gone"]])
        XCTAssertEqual(placed.last?.kind, .passageMissing)
        XCTAssertEqual(placed.last?.id, MarginsReadingSections.passageMissingId)
        XCTAssertEqual(placed.flatMap { $0.threads }.count, 4, "no Margin is left off the page")
    }

    /// Nearly every item has no placements: the page is exactly what it was.
    func testNoPlacementsLeavesThePageAsItWas() {
        let plain = sections(drafts: DraftDetail())
        XCTAssertEqual(plain.map(\.title), ["Paragraphs 1–10", "Paragraphs 11–20"])
        XCTAssertEqual(ids(plain), [["first", "gone", "moved"], ["middle"]])
    }

    /// A missing passage goes after "Not placed yet" too, and only your own Margin's id counts: a friend's Margin that
    /// happens to share the id stays where it is.
    func testMissingComesAfterNotPlacedYetAndOnlyForYourOwn() {
        var drafts = DraftDetail()
        drafts.placements = ["gone": .missing]
        let notebook = ItemNotebook(sections: [
            ItemNotebook.Section(id: "span-0", kind: .span, title: "Paragraphs 1–10", summary: nil, start: 0, entries: [
                ItemNotebook.Entry(marginID: "gone", origin: .own, position: 5, isApproximate: false, createdAt: base),
                ItemNotebook.Entry(marginID: "kept", origin: .own, position: 9, isApproximate: false, createdAt: base),
            ]),
        ])
        let rows = [row("gone"), row("ai-reply"), row("kept"), row("gone", own: false)]
        let built = MarginsReadingSections.build(notebook: notebook, threads: MarginsTabList.threads(rows), unit: .text, drafts: drafts)
        XCTAssertEqual(built.map(\.kind), [.span, .notPlacedYet, .passageMissing])
        XCTAssertEqual(built.map { $0.threads.map(\.root.row.id) }, [
            ["imported-gone", "local-session-1::kept"],
            ["local-session-1::ai-reply"],
            ["local-session-1::gone"],
        ])
        XCTAssertTrue(MarginsReadingSections.isPassageMissing(row("gone"), drafts: drafts))
        XCTAssertFalse(MarginsReadingSections.isPassageMissing(row("gone", own: false), drafts: drafts))
        XCTAssertFalse(MarginsReadingSections.isPassageMissing(row("gone"), drafts: DraftDetail()))
    }
}
