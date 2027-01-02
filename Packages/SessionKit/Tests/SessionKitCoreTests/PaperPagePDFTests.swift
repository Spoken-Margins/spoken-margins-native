import Foundation
import XCTest
@testable import SessionKit

/// #7201: a paper's page gave only the abstract. Word counts below are what the app's capture script and `pdftotext`
/// returned for each real address on 2027-01-02.
final class PaperPagePDFTests: XCTestCase {
    private func words(_ count: Int) -> String { Array(repeating: "word", count: count).joined(separator: " ") }

    private func page(_ count: Int, pdf: String? = "https://example.org/paper.pdf",
                      mode: BrowserTextCaptureMode = .readablePage) -> BrowserTextHandoff {
        BrowserTextHandoff(captureMode: mode, source: .init(url: "https://example.org/abs/1", title: "Paper"),
                           text: words(count), contentFormat: .markdown, paperPDF: pdf)
    }

    func testAbstractPagesAskForTheirPDFAndWholeArticlesDoNot() {
        for (site, count) in [("nber", 143), ("acl", 311), ("neurips", 144), ("pmlr", 907), ("jmlr", 190), ("cvf", 277),
                              ("ijcai", 111), ("biorxiv", 1_134), ("springer", 465), ("arxiv", 312), ("nature preview", 3_239)] {
            XCTAssertNotNil(PaperPagePDF.candidate(for: page(count)), site)
        }
        for (site, count) in [("nature", 8_926), ("frontiers", 14_675), ("cambridge", 30_060)] {
            XCTAssertNil(PaperPagePDF.candidate(for: page(count)), site)
        }
        XCTAssertNil(PaperPagePDF.candidate(for: page(143, pdf: nil)))
        XCTAssertNil(PaperPagePDF.candidate(for: page(143, pdf: "ftp://example.org/paper.pdf")))
        XCTAssertNil(PaperPagePDF.candidate(for: page(143, mode: .selectedText)), "a selection is what was chosen")
        XCTAssertEqual(PaperPagePDF.candidate(for: page(143, pdf: "http://jmlr.org/p.pdf"))?.absoluteString,
                       "https://jmlr.org/p.pdf")
    }

    func testThePDFIsThePaperOnlyWhenItIsMuchLongerThanThePage() {
        for (page, pdf) in [(143, 20_144), (311, 9_861), (907, 10_753), (312, 6_152)] {
            XCTAssertTrue(PaperPagePDF.isThePaper(pdfText: words(pdf), pageText: words(page)), "\(page) \(pdf)")
        }
        XCTAssertTrue(PaperPagePDF.isThePaper(pdfText: words(2_500), pageText: words(1_134)), "a short report")
        for (page, pdf) in [(3_000, 3_900), (900, 1_000), (143, 0)] {
            XCTAssertFalse(PaperPagePDF.isThePaper(pdfText: words(pdf), pageText: words(page)), "\(page) \(pdf)")
        }
    }

    func testAPageKeptWithoutItsPaperSaysSoOnceAtItsEnd() {
        let kept = PaperPagePDF.pageOnly(page(143))
        XCTAssertTrue(kept.text.hasSuffix(PaperPagePDF.closingLine))
        XCTAssertTrue(PaperPagePDF.isPageOnly(kept.text))
        XCTAssertEqual(PaperPagePDF.pageOnly(kept), kept)
        XCTAssertFalse(PaperPagePDF.isPageOnly(page(143).text))
    }

    func testAShortWholeArticleIsNotSaidToBeShort() {
        XCTAssertEqual(PaperPagePDF.pageOnly(page(2_260)), page(2_260))
        XCTAssertEqual(PaperPagePDF.wordCount(String(repeating: "\u{8AD6}", count: 10_000)), 5_000)
    }

    func testAPageKeptWithAndWithoutItsClosingLineIsOneItem() throws {
        let store = InMemorySessionRepository()
        let engine = SessionEngine(profile: .init(id: "p", displayName: "P", capabilities: ["sync": ["canonical_persistence"]]),
                                   repository: store)
        let first = try engine.importBrowserTextInBackground(page(143))
        let again = try engine.importBrowserTextInBackground(PaperPagePDF.pageOnly(page(143)))
        XCTAssertEqual(again.id, first.id)
        XCTAssertEqual(try store.listItems().count, 1)
    }

    /// A page shared from Safari reaches the app through the App Group, and must still name its PDF there.
    func testTheNamedPDFSurvivesTheShareHandoff() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Gate5BrowserTextHandoffStore(baseDirectory: directory)
        try store.save(page(143), payloadID: "paper")
        XCTAssertEqual(try store.handoff(payloadID: "paper").paperPDF, "https://example.org/paper.pdf")
    }

    private func document(_ body: String, sha: String) -> StructuredDocument {
        var document = StructuredDocumentBuilder.build(
            lines: [.init(text: body, role: .body, pageIndex: 0)], engine: "pdfkit_baseline", version: 2, pageCount: 1)
        document.extraction.sourceSHA256 = sha
        return document
    }

    private func importPDF(_ document: StructuredDocument, from address: String, title: String,
                           into engine: SessionEngine) throws -> Item {
        try engine.importBrowserTextInBackground(
            .init(captureMode: .markdownFile, source: .init(url: address, title: title), text: document.text,
                  contentFormat: .plainText), structuredDocument: document)
    }

    func testAPaperAddedByItsPageAndByItsPDFLinkIsOneItem() throws {
        let store = InMemorySessionRepository()
        let engine = SessionEngine(profile: .init(id: "p", displayName: "P", capabilities: ["sync": ["canonical_persistence"]]),
                                   repository: store)
        let paper = document("The whole paper.", sha: "aaa")
        let first = try importPDF(paper, from: "https://example.org/abs/1", title: "A Paper", into: engine)
        let again = try importPDF(paper, from: "https://example.org/pdf/1.pdf", title: "a paper (pdf)", into: engine)
        XCTAssertEqual(again.id, first.id)
        XCTAssertEqual(try store.listItems().count, 1)
        let newBytes = try importPDF(document("The whole paper.", sha: "ccc"), from: "https://example.org/dl/1",
                                     title: "Download", into: engine)
        XCTAssertEqual(newBytes.id, first.id, "a publisher's new bytes are the same paper")
        _ = try importPDF(document("Another paper.", sha: "bbb"), from: "https://example.org/pdf/2.pdf", title: "B",
                          into: engine)
        XCTAssertEqual(try store.listItems().count, 2)
    }

    func testAPaperFromItsPageOpensThatPageAndAPDFLinkStaysAFile() throws {
        let engine = SessionEngine(profile: .init(id: "p", displayName: "P", capabilities: ["sync": ["canonical_persistence"]]),
                                   repository: InMemorySessionRepository())
        let fromPage = try engine.importBrowserTextInBackground(
            .init(captureMode: .markdownFile, source: .init(url: "https://example.org/abs/1", title: "A Paper"),
                  text: "The whole paper.", contentFormat: .plainText, paperPDF: "https://example.org/pdf/1.pdf"),
            structuredDocument: document("The whole paper.", sha: "aaa"))
        XCTAssertEqual(fromPage.mediaType, "pdf")
        XCTAssertEqual(OriginalSourceLink.url(externalReference: fromPage.externalReference,
                                              externalReferenceType: fromPage.externalReferenceType)?.absoluteString,
                       "https://example.org/abs/1")
        let fromLink = try importPDF(document("Another paper.", sha: "bbb"), from: "https://example.org/pdf/2.pdf",
                                     title: "B", into: engine)
        XCTAssertEqual(fromLink.externalReferenceType, "file")
    }
}
