import Foundation
@testable import SessionKit
import XCTest

/// #6520: the Safari toolbar's PDF bytes are refused unread when their text is longer than the cap allows.
final class ToolbarPDFHandoffTests: XCTestCase {
    func testPDFBytesUnderTheCapAreDecoded() {
        let pdf = Data("%PDF-1.7 small".utf8)
        XCTAssertEqual(ToolbarPDFHandoff.pdfData(fromBase64: pdf.base64EncodedString()), pdf)
    }

    func testTheCapsLongestBase64IsAcceptedAndOneCharacterMoreIsRefusedBeforeDecoding() {
        XCTAssertEqual(ToolbarPDFHandoff.maximumBase64Length, 20_971_520)
        var atCap = Data(count: ToolbarPDFHandoff.maximumPDFBytes)
        atCap.replaceSubrange(0..<5, with: Data("%PDF-".utf8))
        let encoded = atCap.base64EncodedString()
        XCTAssertEqual(encoded.utf8.count, ToolbarPDFHandoff.maximumBase64Length)
        XCTAssertEqual(ToolbarPDFHandoff.pdfData(fromBase64: encoded)?.count, ToolbarPDFHandoff.maximumPDFBytes)
        // Longer than the cap allows: refused on its length, whatever it holds (here, not even base64).
        let tooLong = String(repeating: "!", count: ToolbarPDFHandoff.maximumBase64Length + 1)
        XCTAssertNil(ToolbarPDFHandoff.pdfData(fromBase64: tooLong))
        XCTAssertNil(ToolbarPDFHandoff.pdfData(fromBase64: encoded + "AAAA"))
    }

    func testTextThatIsNotAPDFIsRefused() {
        for encoded in [nil, "", "not base64!", Data("<html>Preparing to download</html>".utf8).base64EncodedString()] {
            XCTAssertNil(ToolbarPDFHandoff.pdfData(fromBase64: encoded), String(describing: encoded))
        }
    }
}
