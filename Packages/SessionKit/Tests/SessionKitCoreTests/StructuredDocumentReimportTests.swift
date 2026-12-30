import XCTest
@testable import SessionKit

/// #4587: what a PDF reopened from Files may take from a new reading of the same file.
final class StructuredDocumentReimportTests: XCTestCase {
    private func document(body: String = "We measured sleep.", picture: Bool) -> StructuredDocument {
        var document = StructuredDocumentBuilder.build(lines: [
            .init(text: "Paper", role: .title, pageIndex: 0),
            .init(text: body, role: .body, pageIndex: 0)
        ], engine: "pdfkit_baseline", version: 2, pageCount: 1)
        if picture {
            document.floats.append(.init(id: "figure-1", kind: .figure, label: "Figure 1", pageIndex: 0,
                                         bounds: .init(x: 0.1, y: 0.1, width: 0.8, height: 0.3),
                                         captionSegmentId: document.segments[1].id, textSegmentId: nil))
        }
        return document
    }

    private func adopt(_ new: StructuredDocument, over old: StructuredDocument?) throws -> (Bool, StructuredDocument?) {
        let repository = InMemorySessionRepository()
        if let old { try repository.saveStructuredDocument(old, itemId: "paper") }
        try repository.saveItem(.init(id: "paper", title: "Paper", mediaType: "pdf", text: new.text, externalReference: nil, status: "ready"))
        let taken = try StructuredDocumentReimport.adoptClipRegions(from: new, itemId: "paper", repository: repository)
        return (taken, try repository.loadStructuredDocument(itemId: "paper"))
    }

    func testAnOlderReadingTakesThePictureRegion() throws {
        let (taken, stored) = try adopt(document(picture: true), over: document(picture: false))
        XCTAssertTrue(taken)
        XCTAssertEqual(stored, document(picture: true))
    }

    func testAHeldItemTakesAPictureThatChangesNothingSpoken() throws {
        let repository = InMemorySessionRepository()
        try repository.saveStructuredDocument(document(picture: false), itemId: "paper")
        try repository.saveItem(.init(id: "paper", title: "Paper", mediaType: "pdf", text: document(picture: true).text,
                                      externalReference: nil, status: "ready"))
        XCTAssertTrue(try StructuredDocumentReimport.adoptClipRegions(
            from: document(picture: true), itemId: "paper", held: true, repository: repository))
    }

    func testChangedWordsLeaveTheStoredDocument() throws {
        let (taken, stored) = try adopt(document(body: "We measured dreams.", picture: true), over: document(picture: false))
        XCTAssertFalse(taken)
        XCTAssertEqual(stored, document(picture: false))
    }

    func testAReadingWithFewerPicturesNeverReplacesOneWithMore() throws {
        let (taken, stored) = try adopt(document(picture: false), over: document(picture: true))
        XCTAssertFalse(taken)
        XCTAssertEqual(stored, document(picture: true))
    }

    func testAnItemWithNoStoredDocumentGainsNone() throws {
        let (taken, stored) = try adopt(document(picture: true), over: nil)
        XCTAssertFalse(taken)
        XCTAssertNil(stored)
    }
}
