import XCTest
@testable import SessionKit

final class PDFPlaceholderLineTests: XCTestCase {
    func testOnlyALineThatIsNothingButThePlaceholderMatches() {
        let rows: [(String, Bool)] = [
            ("a1111111111", true),
            (" a1111111111\n", true),
            ("a1111111111 a1111111111 a1111111111 a1111111111 a1111111111", true),
            ("", false),
            ("a", false),
            ("a1", false),
            ("a111111111", false),
            ("a11111111111", false),
            ("A1111111111", false),
            ("b1111111111", false),
            ("1111111111", false),
            ("a1111111111.", false),
            ("a1111111111a1111111111", false),
            ("a1111111111 For many budding scientists", false),
            ("See a1111111111", false),
            ("a 1111111111", false),
        ]
        for (text, expected) in rows {
            XCTAssertEqual(PDFPlaceholderLine.matches(text), expected, "\(text.debugDescription)")
        }
    }
}
