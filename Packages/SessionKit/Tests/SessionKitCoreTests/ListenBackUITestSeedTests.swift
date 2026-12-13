import Foundation
import XCTest
@testable import SessionKit

/// The test-simulator week (#5630) has to make the "Your week" card show and give the week two sources, or the Test
/// Desk can't reach the card, Share, Export or the Margins pane on the week.
final class ListenBackUITestSeedTests: XCTestCase {
    func testTheSeedMakesAnEligibleWeekFromTwoSources() {
        let now = Date()
        let article = ListenBackUITestSeed.margins(now: now)
        let podcast = MarginsTabUITestSeed.ownMargins(createdAt: now, audioPath: { "x/\($0).caf" })
        XCTAssertTrue(ListenBackPlanner.isEligible(createdAt: article.map(\.createdAt), now: now),
                      "the article's Margins alone meet the gate (3 on 2 days)")
        XCTAssertTrue(ListenBackPlanner.isEligible(createdAt: (article + podcast).map(\.createdAt), now: now))
        XCTAssertEqual(Set((article + podcast).map(\.itemId)).count, 2)
        XCTAssertTrue(article.allSatisfy { $0.captureKind == .written && $0.audioPath == nil && $0.hasPlace })
    }

    func testEachMarginSitsOnItsParagraphUnderTheMapsChapters() {
        let text = ListenBackUITestSeed.articleText
        let chapters = ListenBackUITestSeed.map().chapters
        for margin in ListenBackUITestSeed.margins(now: Date()) {
            let start = text.index(text.startIndex, offsetBy: margin.anchor.startChar)
            let end = text.index(text.startIndex, offsetBy: margin.anchor.endChar)
            XCTAssertFalse(text[start..<end].contains("\n"), "one paragraph")
            XCTAssertTrue(chapters.contains { $0.startChar <= margin.anchor.startChar && margin.anchor.startChar < $0.endChar })
        }
        XCTAssertEqual(chapters.last?.endChar, text.count)
    }
}
