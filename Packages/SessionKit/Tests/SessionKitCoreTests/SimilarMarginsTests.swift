import Foundation
@testable import SessionKit
import XCTest

final class SimilarMarginsTests: XCTestCase {
    private struct Table: Decodable {
        struct Pair: Decodable {
            var name: String
            var a: String
            var b: String
            var together: Bool
        }
        var pairs: [Pair]
    }

    /// The shared table: the trial script reads the same file, so the rule it sizes is the rule the phone runs.
    func testTableOfNeighbouringInputs() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/similar-margins-table.json")
        let table = try JSONDecoder().decode(Table.self, from: Data(contentsOf: url))
        XCTAssertGreaterThanOrEqual(table.pairs.count, 10)
        for pair in table.pairs {
            let a = SimilarMargins.contentWords(pair.a)
            let b = SimilarMargins.contentWords(pair.b)
            XCTAssertEqual(SimilarMargins.goTogether(a, b), pair.together, pair.name)
            XCTAssertEqual(SimilarMargins.goTogether(b, a), pair.together, "\(pair.name), reversed")
        }
    }

    func testOnlyMarginsOnDifferentItemsAreJoined() {
        let threads = SimilarMargins.groups([
            .init(marginId: "a", itemId: "pod", words: "tariffs are a checkout tax"),
            .init(marginId: "b", itemId: "pod", words: "the tariff tax at checkout again"),
            .init(marginId: "c", itemId: "article", words: "unrelated sourdough starter"),
        ])
        XCTAssertEqual(threads, [])
    }

    func testAThreadStartsAtItsFirstMarginAndKeepsOneMarginPerItem() {
        let threads = SimilarMargins.groups([
            .init(marginId: "a", itemId: "noahpinion", words: "salaried middle management"),
            .init(marginId: "b", itemId: "sourdough", words: "starter feeding schedule"),
            .init(marginId: "c", itemId: "hardfork", words: "selling to salaried middle managers"),
            .init(marginId: "d", itemId: "hardfork", words: "middle salaried management again"),
            .init(marginId: "e", itemId: "baking", words: "sourdough starter feeding"),
        ])
        // d is on hardfork, which the thread already holds through c, so it isn't added (and isn't left to start
        // a thread with nothing else).
        XCTAssertEqual(threads, [["a", "c"], ["b", "e"]])
    }

    func testAThreadIsCapped() {
        let entries = (0..<7).map { SimilarMargins.Entry(marginId: "m\($0)", itemId: "item\($0)", words: "zoning boards housing") }
        let threads = SimilarMargins.groups(entries)
        XCTAssertEqual(threads.map(\.count), [SimilarMargins.maximumSize, 3])
    }
}
