import XCTest
@testable import SessionKit

/// A scanned PDF read from its page pictures (#6408): which pages are read, in what order, and how they become the
/// document's lines with their pages kept.
final class ScannedPDFTextTests: XCTestCase {
    private func line(_ text: String, x: Double = 0.1, y: Double, width: Double = 0.8, height: Double = 0.02) -> ScannedPDFText.RecognizedLine {
        .init(text: text, bounds: PDFNormalizedRect(x: x, y: y, width: width, height: height))
    }

    // MARK: Text-layer check

    private let page = String(repeating: "A page of real words. ", count: 20)
    private let stamp = "This material may be protected by copyright law (Title 17 U.S. Code). Licensed to one student."

    func testAPDFOfOnlyPicturesIsReadOnEveryPage() {
        XCTAssertEqual(ScannedPDFText.pagesToRecognize(textLayerByPage: [nil, "", " \n"], drawsPictureByPage: [true, true, true]), [0, 1, 2])
    }

    func testAStampOverEachScanStillCountsAsAPicture() {
        XCTAssertLessThan(ScannedPDFText.textLayerCharacterCount(stamp), ScannedPDFText.minimumTextLayerCharacters)
        XCTAssertEqual(ScannedPDFText.pagesToRecognize(textLayerByPage: [stamp, stamp + " 2", stamp], drawsPictureByPage: [true, true, true]), [0, 1, 2])
    }

    func testATypedCoverPageBeforeAScanReadsOnlyTheScannedPages() {
        XCTAssertEqual(ScannedPDFText.pagesToRecognize(textLayerByPage: [page, "", stamp, stamp], drawsPictureByPage: [false, true, true, true]), [1, 2, 3])
    }

    func testAPDFOfTextWithAFewFigurePagesKeepsItsTextLayer() {
        XCTAssertEqual(ScannedPDFText.pagesToRecognize(textLayerByPage: [page, "Figure 2", page, page, ""], drawsPictureByPage: [false, true, false, false, true]), [])
        XCTAssertEqual(ScannedPDFText.pagesToRecognize(textLayerByPage: [page], drawsPictureByPage: [false]), [])
        XCTAssertEqual(ScannedPDFText.pagesToRecognize(textLayerByPage: [], drawsPictureByPage: []), [])
    }

    func testShortPagesOfTheirOwnWordsAreTextNotPictures() {
        // A slide deck or a book of poems: every page short, each in its own words.
        let slides = ["Why we sleep", "Memory and the hippocampus", "Naps help 1", "Questions?"]
        XCTAssertEqual(ScannedPDFText.pagesToRecognize(textLayerByPage: slides, drawsPictureByPage: slides.map { _ in true }), [])
    }

    func testShortPagesThatDifferOnlyByNumberAreTextWhenTheyDrawNoPicture() {
        // A collection with a printed contents page, then one short page per story: "Story 1" to "Story 20" read alike
        // once their numbers are taken out, but no page draws a picture, so none is a scan (#6603).
        let contents = "Collected Stories " + (1...20).map { "Story \($0)" }.joined(separator: " ")
        let stories = (1...20).map { "Story \($0) This is the readable body of Story \($0), with enough ordinary prose." }
        let texts = [contents] + stories
        XCTAssertEqual(ScannedPDFText.pagesToRecognize(textLayerByPage: texts, drawsPictureByPage: texts.map { _ in false }), [])
        // The same pages over scans are stamped scans, and are read.
        XCTAssertEqual(
            ScannedPDFText.pagesToRecognize(textLayerByPage: texts, drawsPictureByPage: [false] + stories.map { _ in true }),
            Array(1...20))
    }

    func testAStampWithNoPictureUnderItIsText() {
        XCTAssertEqual(ScannedPDFText.pagesToRecognize(textLayerByPage: [stamp, stamp, stamp], drawsPictureByPage: [false, false, false]), [])
    }

    func testTypedShortPagesAmongStampedScansDontHideTheScans() {
        // Two bare scans, two stamped scans and three short typed pages: the typed pages must not raise the bar.
        let typed = ["Contents", "Preface", "Index"]
        XCTAssertEqual(
            ScannedPDFText.pagesToRecognize(
                textLayerByPage: ["", "", stamp, stamp] + typed, drawsPictureByPage: [true, true, true, true, false, false, false]),
            [0, 1, 2, 3])
    }

    func testHalfPicturesIsRead() {
        XCTAssertEqual(ScannedPDFText.pagesToRecognize(textLayerByPage: [page, nil], drawsPictureByPage: [false, false]), [1])
    }

    func testCharacterCountIgnoresSpacesAndLineBreaks() {
        XCTAssertEqual(ScannedPDFText.textLayerCharacterCount(" a b\n\tc "), 3)
        XCTAssertEqual(ScannedPDFText.textLayerCharacterCount(nil), 0)
    }

    // MARK: Reading order

    func testOneColumnReadsTopToBottomWhateverOrderTheRecognizerGave() {
        let lines = [line("third", y: 0.5), line("first", y: 0.8), line("short end.", y: 0.6, width: 0.2), line("second", y: 0.7)]
        XCTAssertEqual(ScannedPDFText.readingOrder(lines).map(\.text), ["first", "second", "short end.", "third"])
    }

    func testTwoColumnsReadLeftColumnThenRightUnderAFullWidthTitle() {
        let lines = [
            line("Right one", x: 0.55, y: 0.8, width: 0.38),
            line("Left one", x: 0.07, y: 0.8, width: 0.38),
            line("Right two", x: 0.55, y: 0.77, width: 0.38),
            line("Left two", x: 0.07, y: 0.77, width: 0.38),
            line("Right three", x: 0.55, y: 0.74, width: 0.38),
            line("Left three", x: 0.07, y: 0.74, width: 0.38),
            line("The Title Across Both", x: 0.2, y: 0.9, width: 0.6),
        ]
        XCTAssertEqual(ScannedPDFText.readingOrder(lines).map(\.text),
                       ["The Title Across Both", "Left one", "Left two", "Left three", "Right one", "Right two", "Right three"])
    }

    func testOneColumnWithShortLinesOnTheRightStaysTopToBottom() {
        let lines = [
            line("December 3", x: 0.7, y: 0.9, width: 0.2),
            line("A full line of the letter.", y: 0.8),
            line("ending here.", x: 0.1, y: 0.77, width: 0.2),
            line("Next paragraph starts.", y: 0.74),
            line("Signed, a friend", x: 0.6, y: 0.6, width: 0.3),
            line("P.S. one more line.", y: 0.5),
        ]
        XCTAssertEqual(ScannedPDFText.readingOrder(lines).map(\.text),
                       ["December 3", "A full line of the letter.", "ending here.", "Next paragraph starts.", "Signed, a friend", "P.S. one more line."])
    }

    // MARK: Lines and furniture

    func testEveryLineKeepsItsPageAndPagesComeInOrder() {
        let lines = ScannedPDFText.documentLines(recognizedPages: [
            2: [line("Page three words.", y: 0.5)],
            0: [line("Page one words.", y: 0.5)],
        ])
        XCTAssertEqual(lines.map(\.text), ["Page one words.", "Page three words."])
        XCTAssertEqual(lines.map(\.pageIndex), [0, 2])
        XCTAssertEqual(lines.map(\.role), [.body, .body])
    }

    func testPrintedPageNumbersAtTheEdgeAreFurniture() {
        let lines = ScannedPDFText.documentLines(recognizedPages: [
            0: [line("Body text here.", y: 0.5), line("112", x: 0.48, y: 0.03, width: 0.04)],
            1: [line("- xii -", x: 0.48, y: 0.95, width: 0.04), line("More body.", y: 0.5)],
        ])
        XCTAssertEqual(lines.map(\.role), [.body, .pageFooter, .pageHeader, .body])
    }

    func testARunningHeadRepeatedAtTheTopIsFurnitureButBodyAtTheTopIsNot() {
        var pages: [Int: [ScannedPDFText.RecognizedLine]] = [:]
        for page in 0..<4 {
            pages[page] = [line("Chapter 3 · Memory and Sleep \(40 + page)", y: 0.95), line("Body \(page).", y: 0.5)]
        }
        pages[4] = [line("A sentence that happens to sit high on the page.", y: 0.93)]
        let roles = ScannedPDFText.documentLines(recognizedPages: pages).map(\.role)
        XCTAssertEqual(roles.filter { $0 == .pageHeader }.count, 4)
        XCTAssertEqual(roles.last, .body)
    }

    // A two-page scan (#6519): a repeat can only be on two pages, so both must carry the same words at the same edge.
    private let head = "Chapter 3 · Memory and Sleep"

    func testARunningHeadOnBothPagesOfATwoPageScanIsFurniture() {
        let lines = ScannedPDFText.documentLines(recognizedPages: [
            0: [line("\(head) 41", y: 0.95), line("Body one.", y: 0.5), line("41", x: 0.48, y: 0.03, width: 0.04)],
            1: [line("\(head) 42", y: 0.95), line("Body two.", y: 0.5), line("42", x: 0.48, y: 0.03, width: 0.04)],
        ])
        XCTAssertEqual(lines.map(\.role), [.pageHeader, .body, .pageFooter, .pageHeader, .body, .pageFooter])
    }

    func testARunningFooterOnBothPagesOfATwoPageScanIsFurniture() {
        let lines = ScannedPDFText.documentLines(recognizedPages: [
            0: [line("Body one.", y: 0.5), line("Licensed to one student", y: 0.03)],
            1: [line("Body two.", y: 0.5), line("Licensed to one student", y: 0.03)],
        ])
        XCTAssertEqual(lines.map(\.role), [.body, .pageFooter, .body, .pageFooter])
    }

    func testTwoPageScanEdgeLinesThatDifferOrSwitchEdgesAreBody() {
        // Different top lines: each page opens with its own words.
        let differ = ScannedPDFText.documentLines(recognizedPages: [
            0: [line("The first page opens here.", y: 0.95)],
            1: [line("The second page opens here.", y: 0.95)],
        ])
        XCTAssertEqual(differ.map(\.role), [.body, .body])
        // The same words at the top of one page and the bottom of the other are not a running head.
        let switched = ScannedPDFText.documentLines(recognizedPages: [
            0: [line(head, y: 0.95), line("Body one.", y: 0.5)],
            1: [line("Body two.", y: 0.5), line(head, y: 0.03)],
        ])
        XCTAssertEqual(switched.map(\.role), [.body, .body, .body, .body])
        // The same words twice at the top of one page of two: still one page, not a repeat.
        let onePageTwice = ScannedPDFText.documentLines(recognizedPages: [
            0: [line(head, y: 0.97), line(head, y: 0.93), line("Body one.", y: 0.5)],
            1: [line("Body two.", y: 0.5)],
        ])
        XCTAssertEqual(onePageTwice.map(\.role), [.body, .body, .body, .body])
        // Short top lines (under four letters) are too little to call a repeat.
        let short = ScannedPDFText.documentLines(recognizedPages: [
            0: [line("Ok.", y: 0.95)],
            1: [line("Ok.", y: 0.95)],
        ])
        XCTAssertEqual(short.map(\.role), [.body, .body])
    }

    func testAOnePageScanHasNoRunningHead() {
        let lines = ScannedPDFText.documentLines(recognizedPages: [
            0: [line(head, y: 0.95), line("Body.", y: 0.5), line("7", x: 0.48, y: 0.03, width: 0.04)],
        ])
        XCTAssertEqual(lines.map(\.role), [.body, .body, .pageFooter])
    }

    func testOnThreePagesAHeadOnOnlyTwoIsStillBodyAndEitherEdgeCounts() {
        // Three or more pages behave as before: a repeat needs three pages, at either edge.
        let two = ScannedPDFText.documentLines(recognizedPages: [
            0: [line(head, y: 0.95)], 1: [line(head, y: 0.95)], 2: [line("Body three.", y: 0.5)],
        ])
        XCTAssertEqual(two.map(\.role), [.body, .body, .body])
        let mixed = ScannedPDFText.documentLines(recognizedPages: [
            0: [line(head, y: 0.95)], 1: [line(head, y: 0.03)], 2: [line(head, y: 0.95)],
        ])
        XCTAssertEqual(mixed.map(\.role), [.pageHeader, .pageFooter, .pageHeader])
    }

    func testANumberInTheMiddleOfThePageIsBody() {
        XCTAssertEqual(ScannedPDFText.documentLines(recognizedPages: [0: [line("1984", y: 0.5)]]).map(\.role), [.body])
    }

    func testPageNumberShapes() {
        for text in ["12", "- 12 -", "Page 12", "p. 7", "xii", "[3]"] {
            XCTAssertTrue(ScannedPDFText.isPageNumber(text), text)
        }
        for text in ["12 Angry Men", "Figure 3", "", "Index", "civil", "vivid", "I", "XII CHAPTER"] {
            XCTAssertFalse(ScannedPDFText.isPageNumber(text), text)
        }
    }

    // MARK: Merge with a text layer

    func testReadPagesTakeTheirPlaceAmongTextLayerPagesAndStampsAreDropped() {
        let textLayer = [
            StructuredDocumentLine(text: "Course pack cover", role: .title, pageIndex: 0),
            StructuredDocumentLine(text: "Licensed copy", role: .body, pageIndex: 1),
            StructuredDocumentLine(text: "Typed afterword", role: .body, pageIndex: 3),
        ]
        let recognized = [
            StructuredDocumentLine(text: "Scan one", role: .body, pageIndex: 1),
            StructuredDocumentLine(text: "Scan two", role: .body, pageIndex: 2),
            StructuredDocumentLine(text: "Scan five", role: .body, pageIndex: 4),
        ]
        let merged = ScannedPDFText.merge(textLayer: textLayer, recognized: recognized, recognizedPages: [1, 2, 4])
        XCTAssertEqual(merged.map(\.text), ["Course pack cover", "Scan one", "Scan two", "Typed afterword", "Scan five"])
    }

    // MARK: The document built from them

    func testEachScannedPageStartsItsOwnPassageWithItsPage() {
        let lines = ScannedPDFText.documentLines(recognizedPages: [
            0: [line("First page line one.", y: 0.6), line("First page line two.", y: 0.5)],
            1: [line("Second page.", y: 0.5)],
        ])
        let document = StructuredDocumentBuilder.build(lines: lines, engine: "pdfkit_vision", version: 2, pageCount: 2, segmentPerPage: true)
        XCTAssertEqual(document.segments.map(\.pageIndex), [0, 1])
        XCTAssertTrue(document.text.contains("Second page."))
    }

    func testTextLayerDocumentsKeepOneSegmentAcrossPages() {
        let lines = [StructuredDocumentLine(text: "One.", role: .body, pageIndex: 0), StructuredDocumentLine(text: "Two.", role: .body, pageIndex: 1)]
        let document = StructuredDocumentBuilder.build(lines: lines, engine: "pdfkit_baseline", version: 2, pageCount: 2)
        XCTAssertEqual(document.segments.count, 1)
        XCTAssertEqual(document.text, "One.\nTwo.")
    }
}
