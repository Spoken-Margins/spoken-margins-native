import XCTest
@testable import SessionKit

final class DisplayLineBreaksTests: XCTestCase {
    private let zw = "\u{200B}"

    func testFileNameBreaksBeforeTheExtensionsDot() {
        XCTAssertEqual(DisplayLineBreaks.fileName("Old handout.doc"), "Old handout\(zw).doc")
        XCTAssertEqual(DisplayLineBreaks.fileName("IMG_0412.HEIC"), "IMG_\(zw)0412\(zw).HEIC")
    }

    func testFileNameNeighbours() {
        XCTAssertEqual(DisplayLineBreaks.fileName(""), "")
        XCTAssertEqual(DisplayLineBreaks.fileName("README"), "README")
        XCTAssertEqual(DisplayLineBreaks.fileName(".DS_Store"), ".DS_\(zw)Store")
        XCTAssertEqual(DisplayLineBreaks.fileName("notes-"), "notes-")
        XCTAssertEqual(DisplayLineBreaks.fileName("a.tar.gz"), "a\(zw).tar\(zw).gz")
        XCTAssertEqual(DisplayLineBreaks.fileName("Café–menu.pdf"), "Café–menu\(zw).pdf")
        XCTAssertEqual(DisplayLineBreaks.fileName("week-3_slides.pptx"), "week-\(zw)3_\(zw)slides\(zw).pptx")
    }

    func testFileNameOnlyAddsInvisibleBreaks() {
        for name in ["Old handout.doc", "IMG_0412.HEIC", ".DS_Store", "a-b_c.d", String(repeating: "x_", count: 200)] {
            XCTAssertEqual(DisplayLineBreaks.fileName(name).replacingOccurrences(of: zw, with: ""), name)
        }
    }

    func testAddressKeepsTheTimelineLinkBreaks() {
        XCTAssertEqual(DisplayLineBreaks.address("a.com/b-c"), "a.\(zw)com/\(zw)b-\(zw)c")
    }
}
