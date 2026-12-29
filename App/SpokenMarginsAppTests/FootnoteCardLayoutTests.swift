import SessionKit
import SwiftUI
import UIKit
import XCTest
@testable import SpokenMarginsApp

/// The Footnote card on Now (#3777, Design PR 5) keeps its height inside a budget that leaves room for the title, the
/// transport and the Auto-play row below it, whatever the note's length and the text size. A note of any length shows
/// three lines of its words and scrolls past them, so the card's height is set by that, not by the note.
///
/// The card is drawn with no model at the phone's 393 pt width, as `PinnedMarginCardLayoutTests` draws the Margin card,
/// and gets the same budgets: it sits in the same slot. The test runs in a simulator only.
@MainActor
final class FootnoteCardLayoutTests: XCTestCase {
    private static let width: CGFloat = 393
    private static let budgets: [(size: DynamicTypeSize, label: String, maxHeight: CGFloat)] = [
        (.large, "large", 200),
        (.accessibility3, "accessibility3", 430),
    ]

    private static func height(
        of card: FootnoteCard, reading: Bool, size: DynamicTypeSize, button: FootnoteCardButton? = nil
    ) -> CGFloat {
        UIHostingController(
            rootView: FootnoteCardBody(card: card, reading: reading, button: button).environment(\.dynamicTypeSize, size)
        )
        .sizeThatFits(in: CGSize(width: width, height: 4_000)).height
    }

    /// The card is the same height whatever the note says, so its close button stays put from one note to the next (#7112).
    func testEveryNoteDrawsTheSameCardInsideTheBudget() {
        let long = FootnoteCard(
            label: "1", body: String(repeating: "A long note about where the figure came from and who counted it. ", count: 40))
        let short = FootnoteCard(label: "3", body: "See the appendix.")
        for (size, label, maxHeight) in Self.budgets {
            for reading in [true, false] {
                let tall = Self.height(of: long, reading: reading, size: size)
                XCTAssertLessThanOrEqual(tall, maxHeight, "a long note at \(label), reading \(reading): \(tall) pt tall, budget \(maxHeight) pt")
                let small = Self.height(of: short, reading: reading, size: size)
                XCTAssertEqual(small, tall, accuracy: 1, "a short note at \(label), reading \(reading), draws another height")
                XCTAssertGreaterThan(small, 60, "a note at \(label) drew nothing")
            }
        }
    }

    /// "Chime where cited" adds Hear note / Stop note under the words (#3777, Design PR 6). The budget stays what it was, and
    /// a long note with either button still fits.
    func testTheChimeButtonKeepsTheCardInsideTheSameBudget() {
        let long = FootnoteCard(
            label: "note-1", body: String(repeating: "A long note about where the figure came from and who counted it. ", count: 40))
        for (size, label, maxHeight) in Self.budgets {
            for button in [FootnoteCardButton.hearNote, .stopNote] {
                let tall = Self.height(of: long, reading: button == .stopNote, size: size, button: button)
                XCTAssertLessThanOrEqual(tall, maxHeight, "a long note with \(button.title) at \(label): \(tall) pt tall, budget \(maxHeight) pt")
            }
        }
    }
}
