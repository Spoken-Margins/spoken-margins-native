import Foundation
import XCTest
@testable import SessionKit

/// #6446: a PDF shared from Files over the share's 50 MB limit is refused with its own sentence, never the generic
/// "could not read this share", and the limit stays where it was.
final class SharedPDFTooLargeTests: XCTestCase {
    func testTheLimitIsStillFiftyMebibytes() {
        XCTAssertEqual(SharedPDFTooLarge.maximumBytes, 52_428_800)
    }

    func testAFileOverTheLimitIsRefusedNamingItsSizeAndTheWayInThatTakesIt() {
        let error = SharedPDFTooLarge.refusal(byteCount: SharedPDFTooLarge.maximumBytes + 1, fileName: "Thesis.pdf")
        XCTAssertEqual(error, SharedPDFTooLarge(fileName: "Thesis.pdf"))
        let text = (error as Error?)?.localizedDescription ?? ""
        XCTAssertTrue(text.contains("\u{201C}Thesis.pdf\u{201D}"), text)
        XCTAssertTrue(text.contains("50 MB"), text)
        XCTAssertTrue(text.contains("Files"), text)
        XCTAssertFalse(text.contains("could not read this share"), text)
    }

    func testAFileAtOrUnderTheLimitOrOfUnknownSizeGoesOn() {
        for size in [nil, 0, 1, SharedPDFTooLarge.maximumBytes - 1, SharedPDFTooLarge.maximumBytes] as [Int?] {
            XCTAssertNil(SharedPDFTooLarge.refusal(byteCount: size, fileName: "a.pdf"), "\(String(describing: size))")
        }
    }

    func testAMissingOrOddNameStillReadsAsOneShortLine() {
        let rows: [String?] = [nil, "", "   ", "a\nb\tc.pdf", String(repeating: "n", count: 300) + ".pdf"]
        for name in rows {
            let text = SharedPDFTooLarge(fileName: name).errorDescription ?? ""
            XCTAssertFalse(text.isEmpty, "\(String(describing: name))")
            XCTAssertFalse(text.contains("\n") || text.contains("\t"), text)
            XCTAssertLessThan(text.count, 220, text)
        }
    }
}
