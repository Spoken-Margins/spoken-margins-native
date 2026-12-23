import Foundation
import XCTest
@testable import SessionKit

/// `Contracts/fixtures/link-policy/shareable-links.json` holds the links ShareableLinkPolicy keeps and the ones it
/// leaves out. The web port (`Web/src/packet/links.ts`) and the relay's Go port
/// (`research/B4/server/internal/relay/shareable.go`, which decides what the relay may cache) read the same table, so
/// the three can't drift (#6458).
final class ShareableLinkPolicySharedTableTests: XCTestCase {
    private struct Table: Decodable {
        var shareable: [String]
        var `private`: [String]
    }

    func testEveryRowOfTheSharedTable() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contracts/fixtures/link-policy/shareable-links.json")
        let table = try JSONDecoder().decode(Table.self, from: Data(contentsOf: url))
        XCTAssertFalse(table.shareable.isEmpty)
        XCTAssertFalse(table.private.isEmpty)
        for link in table.shareable {
            XCTAssertEqual(ShareableLinkPolicy.shareableLink(link), link, "shareable: \(link)")
        }
        for link in table.private {
            XCTAssertNil(ShareableLinkPolicy.shareableLink(link), "private: \(link)")
        }
    }
}
