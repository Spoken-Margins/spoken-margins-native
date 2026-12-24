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
        XCTAssertEqual(label(" https://example.com/a ").source, "example.com/a")
        XCTAssertEqual(label("https://example.com/").source, "example.com")
    }

    /// Review (#6461): the source line is host and path only, never a user name, password, query or fragment.
    func testTheSourceLineNeverShowsCredentialsOrAQuery() {
        let shown = label("https://user:pw@feeds.example.com/show/ep%201?token=SECRET&x=1#frag")
        XCTAssertEqual(shown.source, "feeds.example.com/show/ep 1")
        XCTAssertEqual(shown.title, "Link from feeds.example.com")
        for text in [shown.title, shown.source] {
            for secret in ["user", "pw", "SECRET", "token", "frag", "?", "@"] { XCTAssertFalse(text.contains(secret), "\(secret) in \(text)") }
        }
    }

    func testANonLatinHostReadsInItsOwnScript() {
        XCTAssertEqual(label("https://xn--r8jz45g.xn--zckzah/page").title, "Link from \u{4F8B}\u{3048}.\u{30C6}\u{30B9}\u{30C8}")
        XCTAssertEqual(label("https://xn--r8jz45g.xn--zckzah/page").source, "\u{4F8B}\u{3048}.\u{30C6}\u{30B9}\u{30C8}/page")
        XCTAssertEqual(label("https://www.xn--bcher-kva.example/a.pdf").title, "PDF from b\u{FC}cher.example")
        XCTAssertEqual(label("https://xn--zz-invalid!.example/").title, "Link from xn--zz-invalid!.example")
    }

    /// Second review (#6461): a decoded label is shown only when it is letters, marks, digits and hyphens of one script;
    /// anything that could pass for another name keeps its xn-- form.
    func testADecodedHostThatCouldPassForAnotherNameKeepsItsPunycode() {
        for host in ["xn--aaaaaaa", "xn--bankx-vg33a.com", "xn--ab-l3t.com", "xn--pple-43d.com"] {
            let shown = label("https://\(host)/x")
            XCTAssertEqual(shown.source, "\(host)/x", host)
            XCTAssertEqual(shown.title, "Link from \(host)", host)
        }
    }

    func testAOneScriptHostStillReadsDecoded() {
        XCTAssertEqual(label("https://xn--mnchen-3ya.de/").title, "Link from m\u{FC}nchen.de")
        XCTAssertEqual(label("https://xn--r8jz45g.xn--zckzah/").title, "Link from \u{4F8B}\u{3048}.\u{30C6}\u{30B9}\u{30C8}")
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

    /// #6750: a captured page's row shows its own title, and a source line only for a web address. Safari's error page
    /// has a `data:text/html,` address, which showed as the row's source line.
    func testACapturedPageShowsNoSourceLineForAnAddressThatIsNotAWebPage() {
        let rows = [
            "data:text/html,",
            "data:text/html,%3Chtml%3E%3Cbody%3ESafari%20can%27t%20open%20the%20page%3C/body%3E",
            " DATA:text/html;base64,PGh0bWw+ ",
            "about:blank",
            "about:srcdoc",
            "blob:https://example.com/5f6e7d8c-1111-4222-8333-444455556666",
            "file:///private/var/mobile/Containers/Data/Application/1B2C3D4E/tmp/page.html",
            "/private/var/mobile/Containers/Shared/AppGroup/X/page.html",
            "javascript:void(0)",
            "ftp://example.com/a",
            "https://",
            "",
            "   ",
            "not a url",
        ]
        for input in rows {
            let shown = ImportInboxShareLabel(pageURL: input, pageTitle: "Can't Open Page")
            XCTAssertEqual(shown.source, "", input)
            XCTAssertEqual(shown.title, "Can't Open Page", input)
        }
    }

    func testACapturedWebPageShowsItsHostAndPathOnly() {
        let shown = ImportInboxShareLabel(pageURL: "https://user:pw@www.example.com/2026/essay%201?token=SECRET&x=1#frag", pageTitle: "An essay")
        XCTAssertEqual(shown.source, "www.example.com/2026/essay 1")
        XCTAssertEqual(shown.title, "An essay")
        for secret in ["user", "pw", "SECRET", "token", "frag", "?", "@"] { XCTAssertFalse(shown.source.contains(secret), secret) }
        XCTAssertEqual(ImportInboxShareLabel(pageURL: "HTTP://Example.com/", pageTitle: "Home").source, "example.com")
        XCTAssertEqual(ImportInboxShareLabel(pageURL: "https://xn--r8jz45g.xn--zckzah/a", pageTitle: "x").source, "\u{4F8B}\u{3048}.\u{30C6}\u{30B9}\u{30C8}/a")
    }

    func testACapturedPageWithNoTitleIsStillNamed() {
        XCTAssertEqual(ImportInboxShareLabel(pageURL: "https://www.example.com/a", pageTitle: "  ").title, "Page from example.com")
        XCTAssertEqual(ImportInboxShareLabel(pageURL: "data:text/html,", pageTitle: "").title, "Shared page")
        XCTAssertEqual(ImportInboxShareLabel(pageURL: "https://example.com/a", pageTitle: "Line one\nline\ttwo").title, "Line one line two")
        // Review (#6750): joiners and soft hyphens are part of the title, not control characters to blank out.
        for title in ["Family \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} trip", "\u{0645}\u{06CC}\u{200C}\u{062E}\u{0648}\u{0627}\u{0647}\u{0645}", "co\u{00AD}operate"] {
            XCTAssertEqual(ImportInboxShareLabel(pageURL: "https://example.com/a", pageTitle: title).title, title)
        }
        XCTAssertEqual(ImportInboxShareLabel(pageURL: "https://example.com/a", pageTitle: String(repeating: "a", count: 300)).title.count, 200)
    }
}
