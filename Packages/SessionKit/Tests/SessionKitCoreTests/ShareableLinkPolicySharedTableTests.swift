import Foundation
import XCTest
import SessionKitTestInputs
@testable import SessionKit

/// #6458, #6555: one table of links for every port of the rule (`Contracts/fixtures/link-policy/shareable-links.json`).
/// The web test, the packet reader's test and the relay's Go port (`research/B4/server/internal/relay/shareable.go`,
/// which decides what the relay may cache) read the same file, so a homemade public podcast or a paid feed reads the
/// same in all of them.
final class ShareableLinkPolicySharedTableTests: XCTestCase {
    private struct Table: Decodable {
        let shareable: [String]
        let `private`: [String]
    }

    func testEveryRowOfTheSharedTable() throws {
        let data = try Data(contentsOf: TestInputs.url(.contracts, "fixtures/link-policy/shareable-links.json"))
        let table = try JSONDecoder().decode(Table.self, from: data)
        XCTAssertGreaterThan(table.shareable.count, 100)
        XCTAssertGreaterThan(table.private.count, 200)
        for link in table.shareable {
            XCTAssertEqual(ShareableLinkPolicy.shareableLink(link), link, "a public link was withheld")
        }
        for link in table.private {
            XCTAssertNil(ShareableLinkPolicy.shareableLink(link), "a private link was let through: \(link)")
        }
    }
}
