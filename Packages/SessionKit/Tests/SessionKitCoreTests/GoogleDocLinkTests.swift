import Foundation
import XCTest
@testable import SessionKit

/// #2998: which links are a Google Doc to export, and what Google's answer means. A table of neighbouring inputs, as
/// AGENTS.md asks for a matching rule.
final class GoogleDocLinkTests: XCTestCase {
    private let id = "1AbC-dEf_GhIjKlMnOpQrStUvWxYz0123456789"

    func testEveryWayALinkToTheSameDocIsWrittenFindsIt() throws {
        let rows = [
            "https://docs.google.com/document/d/\(id)/edit",
            "https://docs.google.com/document/d/\(id)/edit?usp=sharing",
            "https://docs.google.com/document/d/\(id)/view",
            "https://docs.google.com/document/d/\(id)/mobilebasic",
            "https://docs.google.com/document/d/\(id)",
            "https://docs.google.com/document/d/\(id)/",
            "https://docs.google.com/document/d/\(id)/edit#heading=h.x",
            "https://docs.google.com/document/u/1/d/\(id)/edit",
            "https://docs.google.com/document/u/0/d/\(id)/edit?tab=t.0",
            "HTTPS://DOCS.GOOGLE.COM/document/d/\(id)/edit",
            "  https://docs.google.com/document/d/\(id)/edit \n",
            "docs.google.com/document/d/\(id)/edit",
            "http://docs.google.com/document/d/\(id)/edit",
            // Google's own redirect link, as Gmail and Calendar wrap it.
            "https://www.google.com/url?q=https://docs.google.com/document/d/\(id)/edit&sa=D&source=calendar",
            "https://www.google.com/url?q=https%3A%2F%2Fdocs.google.com%2Fdocument%2Fd%2F\(id)%2Fedit%3Fusp%3Dmeet",
            // An Outlook Safe Link.
            "https://nam12.safelinks.protection.outlook.com/?url=https%3A%2F%2Fdocs.google.com%2Fdocument%2Fd%2F\(id)%2Fedit&data=05",
        ]
        for row in rows {
            XCTAssertEqual(GoogleDocLink.parse(row)?.id, id, row)
        }
    }

    func testLinksThatAreNotADocToExportAreLeftAlone() {
        let rows = [
            // Published Docs are ordinary public web pages.
            "https://docs.google.com/document/d/\(id)/pub",
            "https://docs.google.com/document/d/e/2PACX-1vT\(id)/pub",
            "https://docs.google.com/document/d/e/2PACX-1vT\(id)/pubhtml",
            // Other Google files.
            "https://docs.google.com/spreadsheets/d/\(id)/edit",
            "https://docs.google.com/presentation/d/\(id)/edit",
            "https://drive.google.com/file/d/\(id)/view",
            "https://docs.google.com/forms/d/\(id)/viewform",
            // Lookalikes.
            "https://docs.google.com.evil.test/document/d/\(id)/edit",
            "https://evil.test/docs.google.com/document/d/\(id)/edit",
            "https://www.google.com/url?q=https://evil.test/document/d/\(id)/edit",
            // Broken.
            "https://docs.google.com/document/d//edit",
            "https://docs.google.com/document/d/short/edit",
            "https://docs.google.com/document/",
            "",
            "   ",
            "notes from the budget sync",
            "ftp://docs.google.com/document/d/\(id)/edit",
            "https://docs.google.com/document/d/\(id)/edit and more words",
        ]
        for row in rows {
            XCTAssertNil(GoogleDocLink.parse(row), row)
        }
    }

    func testTheExportAndTheDocumentAddresses() throws {
        let link = try XCTUnwrap(GoogleDocLink.parse("https://docs.google.com/document/u/2/d/\(id)/edit?usp=sharing"))
        XCTAssertEqual(link.exportURL.absoluteString, "https://docs.google.com/document/d/\(id)/export?format=docx")
        XCTAssertEqual(link.documentURL.absoluteString, "https://docs.google.com/document/d/\(id)/edit")
        XCTAssertEqual(GoogleDocLink.maximumExportBytes, TranscriptImport.maximumBytes)
    }

    // MARK: Google's answer

    private func classify(
        _ status: Int, hosts: [String] = [], final: String? = nil, type: String? = nil, headers: [String: String] = [:]
    ) -> GoogleDocExportOutcome {
        GoogleDocExportOutcome.classify(
            status: status, redirectHosts: hosts, finalURL: final.flatMap(URL.init(string:)), contentType: type, headers: headers)
    }

    func testAnOpenDocComesBackAsAWordFileNamedByGoogle() {
        let docx = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        XCTAssertEqual(
            classify(200, hosts: ["doc-0s-4c-docs.googleusercontent.com"], type: docx, headers: [
                "Content-Disposition": "attachment; filename=\"Budget sync.docx\"; filename*=UTF-8''Budget%20sync%20%E2%80%93%20Notes%20by%20Gemini.docx",
            ]),
            .file(name: "Budget sync \u{2013} Notes by Gemini.docx"))
        XCTAssertEqual(
            classify(200, type: docx, headers: ["content-disposition": "attachment; filename=\"Minutes.docx\""]),
            .file(name: "Minutes.docx"))
        XCTAssertEqual(classify(200, type: docx), .file(name: "Google Doc.docx"))
    }

    /// Google's real answers, recorded 2026-12-06 from this session (status, hosts and header names only, no body): an
    /// open Doc's export is a 307 to `doc-0s-bg-docstext.googleusercontent.com`, then a 200 Word file; a Doc that isn't
    /// there is a 404 `text/html`.
    func testGooglesRecordedAnswersAreReadRight() {
        XCTAssertTrue(GoogleDocExportOutcome.followsRedirect(to: URL(string: "https://doc-0s-bg-docstext.googleusercontent.com/export/x")!))
        XCTAssertEqual(
            classify(200, hosts: ["doc-0s-bg-docstext.googleusercontent.com"],
                     final: "https://doc-0s-bg-docstext.googleusercontent.com/export/x",
                     type: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                     headers: ["content-disposition": "attachment; filename=\"ImprovingWritingwithGoogleDocs.docx\"; filename*=UTF-8''Improving%20Writing%20with%20Google%20Docs.docx"]),
            .file(name: "Improving Writing with Google Docs.docx"))
        XCTAssertEqual(classify(404, type: "text/html; charset=utf-8"), .needsSignIn)
    }

    func testEveryWayGoogleSaysPrivateShowsTheCopySteps() {
        XCTAssertEqual(classify(302, hosts: ["accounts.google.com"], final: "https://accounts.google.com/ServiceLogin?continue=x"), .needsSignIn)
        XCTAssertEqual(classify(302, hosts: ["acme.okta.com"], final: "https://acme.okta.com/sso/saml"), .needsSignIn)
        XCTAssertEqual(classify(302, hosts: ["login.microsoftonline.com"]), .needsSignIn)
        XCTAssertEqual(classify(401), .needsSignIn)
        XCTAssertEqual(classify(403), .needsSignIn)
        XCTAssertEqual(classify(404), .needsSignIn)
        XCTAssertEqual(classify(200, type: "text/html; charset=utf-8"), .needsSignIn)
        XCTAssertEqual(classify(200, headers: ["Content-Type": "text/html"]), .needsSignIn)
        // An http: hop is never followed.
        XCTAssertEqual(classify(302, hosts: ["docs.google.com"], final: "http://docs.google.com/x"), .needsSignIn)
    }

    func testARateLimitOrAServerFaultIsNotCalledPrivate() {
        XCTAssertEqual(classify(429), .unavailable)
        XCTAssertEqual(classify(503), .unavailable)
        XCTAssertEqual(classify(500), .unavailable)
        XCTAssertEqual(classify(302, hosts: ["www.google.com"], final: "https://www.google.com/sorry/index?continue=x"), .unavailable)
    }

    func testAnExportOverTheCapIsTooLarge() {
        XCTAssertEqual(
            classify(200, type: "application/octet-stream", headers: ["Content-Length": "\(GoogleDocLink.maximumExportBytes + 1)"]),
            .tooLarge)
        XCTAssertEqual(
            classify(200, type: "application/octet-stream", headers: ["Content-Length": "\(GoogleDocLink.maximumExportBytes)"]),
            .file(name: "Google Doc.docx"))
    }

    func testOnlyGoogleDocsAndItsFileHostAreFollowed() {
        XCTAssertTrue(GoogleDocExportOutcome.followsRedirect(to: URL(string: "https://doc-0s-4c-docs.googleusercontent.com/export/x")!))
        XCTAssertTrue(GoogleDocExportOutcome.followsRedirect(to: URL(string: "https://docs.google.com/document/d/x/export")!))
        XCTAssertFalse(GoogleDocExportOutcome.followsRedirect(to: URL(string: "http://doc-0s-4c-docs.googleusercontent.com/x")!))
        XCTAssertFalse(GoogleDocExportOutcome.followsRedirect(to: URL(string: "https://accounts.google.com/ServiceLogin")!))
        XCTAssertFalse(GoogleDocExportOutcome.followsRedirect(to: URL(string: "https://googleusercontent.com.evil.test/x")!))
    }

    func testAFileNameNeverCarriesAFolderOrLosesItsType() {
        XCTAssertEqual(GoogleDocExportOutcome.fileName(fromContentDisposition: "attachment; filename=\"../../etc/notes\""), ".._.._etc_notes.docx")
        XCTAssertEqual(GoogleDocExportOutcome.fileName(fromContentDisposition: "attachment; filename=\"a\\\\b.docx\""), "a__b.docx")
        XCTAssertEqual(
            GoogleDocExportOutcome.fileName(fromContentDisposition: "attachment; filename=\"Budget sync - 2026/12/03 10:00 GMT - Notes by Gemini.docx\""),
            "Budget sync - 2026_12_03 10:00 GMT - Notes by Gemini.docx", "the whole name survives a slash date")
        XCTAssertEqual(GoogleDocExportOutcome.fileName(fromContentDisposition: "attachment; filename=\"\""), "Google Doc.docx")
        XCTAssertEqual(GoogleDocExportOutcome.fileName(fromContentDisposition: "attachment; filename=\"x; y.docx\""), "x; y.docx")
        XCTAssertEqual(GoogleDocExportOutcome.fileName(fromContentDisposition: nil), "Google Doc.docx")
    }
}
