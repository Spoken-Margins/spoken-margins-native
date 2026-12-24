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

    func testARelabelledLineLeavesTheTextAsItsFirstRoleMadeIt() {
        let neighbours: [StructuredDocument.Role] = [.body, .table, .frontMatter]
        for earlier in [StructuredDocument.Role.table, .body] {
            for before in neighbours {
                for after in neighbours {
                    func build(relabel: Bool) -> StructuredDocument {
                        var placeholder = StructuredDocumentLine(text: "a1111111111", role: earlier)
                        if relabel {
                            placeholder.joinsAs = earlier
                            placeholder.role = .frontMatter
                        }
                        return StructuredDocumentBuilder.build(
                            lines: [StructuredDocumentLine(text: "Before.", role: before), placeholder, placeholder,
                                    StructuredDocumentLine(text: "After.", role: after)],
                            engine: "test", version: 2, pageCount: 1)
                    }
                    let relabelled = build(relabel: true)
                    XCTAssertEqual(relabelled.text, build(relabel: false).text, "\(before) \(earlier) \(after)")
                    let text = relabelled.text as NSString
                    for segment in relabelled.segments {
                        let words = text.substring(with: NSRange(location: segment.range.start, length: segment.range.length))
                        if words.contains("a1111111111") {
                            XCTAssertEqual(words, "a1111111111\na1111111111")
                            XCTAssertEqual(segment.role, .frontMatter)
                        }
                    }
                }
            }
        }
    }
}
