import Foundation
import SessionKit
import SessionKitPersistence
import XCTest

/// Margins load oldest made first, whatever was written last (#7175): a line-up and its Undo, a star or a transcript
/// rewrite a row, and "Recent Margins", exports and summaries take the order they are given.
final class MarginLoadOrderTests: XCTestCase {
    func testRewritingAMarginLeavesEveryLoadInTheOrderTheMarginsWereMade() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("margin-order-\(UUID().uuidString).sqlite").path
        let store = try SQLiteSessionStore(path: path)
        // Made in an order that is not id order, as random written-Margin ids are. Two share a creation time.
        let made: [(String, TimeInterval)] = [("ij-written-c", 0), ("ij-written-a", 60), ("ij-written-b", 60), ("ij-written-0", 120)]
        for (id, seconds) in made.reversed() {
            try store.saveInterjection(Interjection(
                id: id, itemId: "item", sessionId: "session", targetType: .item, targetId: "item",
                createdAt: Date(timeIntervalSince1970: 1_800_000_000 + seconds), roughPercent: 0,
                anchor: Anchor(anchorType: .text, startChar: 0, endChar: 1, anchorBefore: "", anchorAfter: "", playbackRateObserved: 1),
                audioPath: nil, audioStatus: "none", transcriptionStatus: "none", transcript: nil, cleanedTranscript: nil,
                displayText: nil, status: "active"
            ))
        }
        let expected = made.map(\.0)
        XCTAssertEqual(try store.loadInterjections(sessionId: "session").map(\.id), expected)
        XCTAssertEqual(try store.loadInterjections(itemId: "item").map(\.id), expected)
    }
}
