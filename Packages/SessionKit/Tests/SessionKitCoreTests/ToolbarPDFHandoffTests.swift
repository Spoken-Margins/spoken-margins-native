import Foundation
@testable import SessionKit
import XCTest

/// #6520: a PDF the Safari toolbar hands over as bytes keeps its web address, and oversized text is refused unread.
final class ToolbarPDFHandoffTests: XCTestCase {
    private let file = URL(fileURLWithPath: "/tmp/SharedPDFHandoffs/ABC/f1000research-12-147832.pdf")

    func testAFileFromAPageRecordsThePagesAddressSoTheLibraryFindsItAgain() {
        let address = "https://pmc.ncbi.nlm.nih.gov/articles/PMC13305550/pdf/f1000research-12-147832.pdf"
        XCTAssertEqual(ToolbarPDFHandoff.recordedSourceAddress(fileURL: file, webAddress: address), address)
    }

    func testTheWebAddressIsKeptOnlyWhenItIsHTTPSWithAHostAndNoCredentials() {
        let rows: [(String?, String?)] = [
            ("https://example.org/a.pdf", "https://example.org/a.pdf"),
            ("https://example.org/a.pdf?download=1", "https://example.org/a.pdf?download=1"),
            ("HTTPS://Example.org/a.pdf", "HTTPS://Example.org/a.pdf"),
            ("http://example.org/a.pdf", nil),
            ("https://user:secret@example.org/a.pdf", nil),
            ("https://user@example.org/a.pdf", nil),
            ("https:///a.pdf", nil),
            ("file:///var/mobile/a.pdf", nil),
            ("blob:https://example.org/3f1c", nil),
            ("not a url", nil),
            ("", nil),
            (nil, nil)
        ]
        for (input, expected) in rows {
            XCTAssertEqual(ToolbarPDFHandoff.webSourceAddress(input), expected, String(describing: input))
        }
    }

    func testWithoutAUsableWebAddressTheShareSheetsFileAddressIsRecordedAsBefore() {
        XCTAssertEqual(ToolbarPDFHandoff.sharedFilePrefix, MarginPlacementCheck.sharedFilePrefix)
        for web in [nil, "http://example.org/a.pdf", "https://user:pw@example.org/a.pdf"] {
            XCTAssertEqual(
                ToolbarPDFHandoff.recordedSourceAddress(fileURL: file, webAddress: web),
                "shared-file://share-sheet/f1000research-12-147832.pdf"
            )
        }
        let spaced = URL(fileURLWithPath: "/tmp/SharedPDFHandoffs/ABC/My Paper.pdf")
        XCTAssertEqual(
            ToolbarPDFHandoff.recordedSourceAddress(fileURL: spaced, webAddress: nil),
            "shared-file://share-sheet/My%20Paper.pdf"
        )
    }

    /// #6559: a PDF the share sheet read in a Safari page carries the page's address, as the toolbar's does.
    func testASharedPagesPDFCarriesThePDFsAddressFirstThenThePagesAndNeverCredentials() {
        let pdf = "https://pmc.ncbi.nlm.nih.gov/articles/PMC13305550/pdf/f1000research-12-147832.pdf"
        let page = "https://pmc.ncbi.nlm.nih.gov/articles/PMC13305550/"
        let rows: [([String: Any], String?)] = [
            (["documentURL": pdf, "url": page, "isPDFDocument": true, "pdfBase64": "JVBERi0="], pdf),
            (["url": pdf], pdf),
            (["documentURL": "", "url": pdf], pdf),
            (["documentURL": "https://user:pw@example.org/a.pdf", "url": pdf], pdf),
            (["documentURL": "http://example.org/a.pdf", "url": "blob:https://example.org/3f1c"], nil),
            (["documentURL": "file:///var/mobile/a.pdf"], nil),
            (["canonicalURL": pdf], nil),
            (["documentURL": 42], nil),
            ([:], nil)
        ]
        for (results, expected) in rows {
            XCTAssertEqual(ToolbarPDFHandoff.pageSourceAddress(fromPageResults: results), expected, String(describing: results))
        }
        let file = URL(fileURLWithPath: "/tmp/SharedPDFHandoffs/ABC/f1000research-12-147832.pdf")
        XCTAssertEqual(
            ToolbarPDFHandoff.recordedSourceAddress(
                fileURL: file,
                webAddress: ToolbarPDFHandoff.pageSourceAddress(fromPageResults: ["documentURL": pdf])
            ),
            pdf
        )
    }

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
