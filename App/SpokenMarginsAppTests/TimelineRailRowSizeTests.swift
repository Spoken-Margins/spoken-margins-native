@testable import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// #4778: compact Timeline rows. A folded chapter with a one-line title was at least 92 pt plus 12 pt below; it is now a
/// header of about 50 pt, with no text made smaller. At accessibility sizes the row grows to hold every part: nothing clips.
@MainActor
final class TimelineRailRowSizeTests: XCTestCase {
    /// A 390 pt phone, less 36 pt of screen padding and the 52 pt the fold control and its gap take at least.
    private let width: CGFloat = 302

    func testAFoldedOneLineChapterIsACompactHeader() {
        let row = chapterRow(title: "Introduction", corner: "12%", hidden: 12)
        XCTAssertLessThanOrEqual(height(row, .large), 60, "6 pt below included")
    }

    func testAFoldedChapterWithALongerTitleStaysCompact() {
        let row = chapterRow(title: "The Quest for Sane Regulations", corner: "about 65%", hidden: 12)
        // The title has about 140 pt beside the rail, icon and corner, so it may take two or three lines. Even at three it
        // stays under today's floor of 104 pt (a 92 pt card and 12 pt below), which is the claim this test pins.
        XCTAssertLessThanOrEqual(height(row, .large), 96)
    }

    func testALinkRowFoldsItsHostIntoItsKindLine() {
        let element = SourceElement(id: "l", kind: .link, start: 0, label: "Senator Chris Van Hollen", url: "https://x.com/s")
        let entry = TimelineRailEntry(id: "source.element.l", position: 50, rank: 0, provenance: .source,
                                      title: element.label, detail: "", action: .sourceElement(element))
        let row = TimelineRailRow(entry: entry, isCurrent: false, isFirst: false, isLast: false, action: {})
        XCTAssertLessThanOrEqual(height(row, .large), 76)
    }

    func testAtAnAccessibilitySizeTheChapterRowHoldsItsTitleAndPlace() {
        let title = "The Quest for Sane Regulations"
        let corner = "about 65%"
        let row = chapterRow(title: title, corner: corner, hidden: 12)
        // Measured wider than the card's text column, so these heights are a floor for what the row must hold.
        let textWidth = width - 24
        let titleHeight = height(Text(title).font(.headline), .accessibility3, width: textWidth)
        let cornerHeight = height(Text(corner).font(.caption.monospacedDigit()), .accessibility3, width: textWidth)
        XCTAssertGreaterThanOrEqual(height(row, .accessibility3), titleHeight + cornerHeight + 4 + 20 + 6,
                                    "the title and the place stack, and neither is clipped")
    }

    // MARK: #5624: a reply's chapter is a compact header, and a note is quiet

    func testAReplyChapterIsAsTallAsAnItemChapterWithTheSameTitle() {
        let title = "Salvage rights"
        let item = chapterRow(title: title, corner: "40%", hidden: nil)
        let reply = replyChapterRow(title: title)
        XCTAssertEqual(height(reply, .large), height(item, .large), accuracy: 0.5,
                       "the same compact header, one step in, with no fold control")
    }

    func testAtTheLargestSizeAReplyChapterHoldsItsTitleAndPlace() {
        let title = "What the wreck records about the storm"
        let row = replyChapterRow(title: title)
        let textWidth = width - 24 - 20
        let titleHeight = height(Text(title).font(.headline), .accessibility5, width: textWidth)
        let cornerHeight = height(Text("40%").font(.caption.monospacedDigit()), .accessibility5, width: textWidth)
        XCTAssertGreaterThanOrEqual(height(row, .accessibility5), titleHeight + cornerHeight + 4 + 20 + 6,
                                    "the title and the place stack, and neither is clipped")
    }

    func testAFootnoteRowIsItsKindLineAndAtMostTwoQuietLines() {
        let words = String(repeating: "The survey was funded by the harbour trust and run over three winters. ", count: 4)
        let note = FootnoteTimelineEntry(label: "3", citationStart: 0, sentenceStart: 0, noteText: words)
        let entry = TimelineRailEntry(id: "footnote.3", position: 48, rank: 0, provenance: .source, title: words, detail: "",
                                      action: .footnote(note))
        let row = TimelineRailRow(entry: entry, isCurrent: false, isFirst: false, isLast: false, action: {})
        let textWidth = width - 30 - 14 - 30
        let kindLine = height(Text("Footnote 3").font(.caption.weight(.semibold)), .large, width: textWidth)
        let twoLines = height(Text(words).font(.subheadline).lineLimit(2), .large, width: textWidth)
        XCTAssertLessThanOrEqual(height(row, .large), max(92, kindLine + 7 + twoLines + 30) + 12 + 1)
    }

    // MARK: helpers

    private func replyChapterRow(title: String) -> TimelineRailRow {
        let turn = ConversationTurn(id: "turn-002", sessionId: "s", role: "assistant", turnType: "assistant_response",
                                    status: "complete", sourceInterjectionIds: [])
        let chapter = Chapter(id: "c", title: title, startChar: 0, endChar: 10, percent: 40)
        var entry = TimelineRailEntry(id: "turnChapter.turn-002.c", position: 40, rank: 0, provenance: .assistantResponse,
                                      title: title, detail: "", action: .turnChapter(turn, chapter))
        entry.nestedIn = "AI Response 2"
        entry.nestedProvenance = .assistantResponse
        return TimelineRailRow(entry: entry, isCurrent: false, isFirst: false, isLast: false, action: {})
    }

    private func chapterRow(title: String, corner: String, hidden: Int?) -> TimelineRailRow {
        let chapter = Chapter(id: "c", title: title, startChar: 0, endChar: 10, percent: 50)
        let entry = TimelineRailEntry(id: "source.chapter.c", position: 50, rank: 0, provenance: .source, title: title,
                                      detail: "", action: .chapter(chapter),
                                      positionLabel: .init(corner: corner, spoken: corner))
        return TimelineRailRow(entry: entry, isCurrent: false, isFirst: false, isLast: false,
                               hidden: hidden.map { .init(hiddenCount: $0, hasNew: false, containsCurrent: false) }, action: {})
    }

    private func height(_ view: some View, _ size: DynamicTypeSize, width: CGFloat? = nil) -> CGFloat {
        let root = view
            .frame(width: width ?? self.width)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.dynamicTypeSize, size)
        return UIHostingController(rootView: root).sizeThatFits(in: CGSize(width: width ?? self.width, height: 4_000)).height
    }
}
