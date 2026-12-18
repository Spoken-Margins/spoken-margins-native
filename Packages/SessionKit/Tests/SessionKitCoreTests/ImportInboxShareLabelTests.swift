import Foundation
import XCTest
@testable import SessionKit

/// #6461: an Import Inbox row for a share that failed is titled by what the share was, and never shows a file path.
final class ImportInboxShareLabelTests: XCTestCase {
    private let container = "file:///private/var/mobile/Containers/Shared/AppGroup/1B2C3D4E-0000-4000-8000-ABCDEFABCDEF/SharedPDFHandoffs/5F6E7D8C-1111-4222-8333-444455556666/"

    private func label(_ input: String, _ surface: String = "share_sheet") -> ImportInboxShareLabel {
        ImportInboxShareLabel(inputURL: input, sourceSurface: surface)
    }

    func testAPDFSharedFromFilesIsTitledByItsNameAndShowsNoPath() {
        let rows = [
            (container + "Annual%20Report.pdf", "Annual Report.pdf"),
            (container + "r%C3%A9sum%C3%A9.PDF", "r\u{E9}sum\u{E9}.PDF"),
            ("/private/var/mobile/Containers/Shared/AppGroup/X/SharedPDFHandoffs/Y/Notes.pdf", "Notes.pdf"),
        ]
        for (input, name) in rows {
            let shown = label(input, "share_sheet_pdf_file")
            XCTAssertEqual(shown.title, name, input)
            XCTAssertEqual(shown.source, "PDF shared from another app", input)
        }
    }

    func testAWebLinkIsTitledByItsSiteAndKind() {
        XCTAssertEqual(label("https://www.example.com/2026/essay").title, "Link from example.com")
        XCTAssertEqual(label("https://arxiv.org/pdf/2501.01234", "share_sheet_pdf").title, "PDF from arxiv.org")
        XCTAssertEqual(label("https://example.org/paper.PDF").title, "PDF from example.org")
        XCTAssertEqual(label("https://x.org/a.pdf", "safari_extension_pdf").title, "PDF from x.org")
        XCTAssertEqual(label("https://docs.google.com/document/d/abc/edit").title, "Google Doc")
        XCTAssertEqual(label("https://podcasts.apple.com/us/podcast/id1").title, "Link from podcasts.apple.com")
        XCTAssertEqual(label(" https://example.com/a ").source, "https://example.com/a")
    }

    func testNothingTheListenerReadsIsEverAFilePath() {
        let inputs = [
            container + "a.pdf", container, "file:///", "file://", "/var/mobile/x.txt", "/", "",
            "   ", "not a link", "spokenmargins://source-link?inputURL=x", container + "Name%0AWith%09Breaks.pdf",
            container + String(repeating: "n", count: 300) + ".pdf",
        ]
        for input in inputs {
            for surface in ["share_sheet", "share_sheet_pdf_file", "share_sheet_pdf", "link_list", ""] {
                let shown = label(input, surface)
                for text in [shown.title, shown.source] {
                    XCTAssertFalse(text.contains("file:"), "\(input) \(surface): \(text)")
                    XCTAssertFalse(text.contains("/private/") || text.contains("/var/") || text.contains("Containers"), "\(input): \(text)")
                    XCTAssertFalse(text.contains("\n") || text.contains("\t"), "\(input): \(text)")
                }
                XCTAssertFalse(shown.title.isEmpty, "\(input) \(surface)")
                XCTAssertLessThanOrEqual(shown.title.count, 60, input)
                XCTAssertNotEqual(shown.title, "Podcast or audio link", input)
            }
        }
    }

    func testSomethingThatIsNotALinkIsNamedPlainly() {
        XCTAssertEqual(label("").title, "Something you shared")
        XCTAssertEqual(label("not a link").title, "Something you shared")
        XCTAssertEqual(label("not a link").source, "")
    }
}
