import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitEPUB
import ZIPFoundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// #6007: one assignment's Margins as a page to write an essay from: the order, the words rule, the citations, the
/// keep-together guess, the stored assignment mark, and the Word file itself.
final class EssayPageTests: XCTestCase {
    private let promptText = "Essay 2.\n\nIs a person the same person across a lifetime? Answer using at least two readings.\n"
    private let readingText = "Memory and the self.\n\nPatients who lose their episodic memory still report a stable sense of who they are. That surprised us.\n"

    private func margin(
        _ id: String, item: String, at startChar: Int, transcript: String? = nil, cleaned: String? = nil,
        display: String? = nil, written: Bool = false, mediaMs: Int? = nil, status: String = "active", createdAt: Double = 1
    ) -> Interjection {
        Interjection(
            id: id, itemId: item, sessionId: "s", targetType: .item, targetId: item,
            createdAt: Date(timeIntervalSince1970: createdAt), roughPercent: 0,
            anchor: Anchor(anchorType: mediaMs == nil ? .text : .media, startChar: startChar, endChar: startChar + 1,
                           anchorBefore: "", anchorAfter: "", mediaTimeMs: mediaMs),
            audioPath: written ? nil : "\(id).m4a", audioStatus: written ? "none" : "ready",
            transcriptionStatus: transcript == nil && !written ? "pending" : "transcribed",
            transcript: transcript, cleanedTranscript: cleaned, displayText: display, status: status,
            captureKind: written ? .written : .audio)
    }

    private func offset(_ needle: String, in text: String) -> Int {
        text.distance(from: text.startIndex, to: text.range(of: needle)!.lowerBound)
    }

    private func item(_ id: String, _ title: String, text: String?, mediaType: String = "text", author: String? = nil) -> Item {
        var item = Item(id: id, title: title, mediaType: mediaType, text: text, externalReference: nil, status: "ready")
        item.author = author
        return item
    }

    private func page() -> EssayPage {
        let prompt = item("prompt", "Essay 2 prompt", text: promptText)
        let reading = item("klein", "Klein 2015, Memory and the self", text: readingText, author: "Stan Klein")
        let podcast = item("pod", "Hard Fork", text: nil, mediaType: "audio")
        let readingMargins = [
            margin("k2", item: "klein", at: offset("That surprised", in: readingText), transcript: "um start the second section here",
                   cleaned: "Start the second section here.", display: "Start the second section here.", createdAt: 3),
            margin("k1", item: "klein", at: offset("Patients", in: readingText), transcript: "This is the opposite of Parfit",
                   display: "This is the opposite of what Parfit would predict.", createdAt: 2),
            margin("k3", item: "klein", at: offset("Memory", in: readingText), transcript: nil),
            margin("k4", item: "klein", at: 0, transcript: "deleted one", status: "deleted"),
        ]
        let promptMargins = [
            margin("p1", item: "prompt", at: offset("Is a person", in: promptText), display: "I think the answer is no.", written: true),
        ]
        let podMargins = [margin("h1", item: "pod", at: 0, transcript: "Good counterexample", mediaMs: 760_500)]
        // The reading comes first in the collection; the assignment still heads the page.
        return EssayPage.make(title: "Essay 2: Memory and the self", sources: [
            .init(item: reading, isAssignment: false, margins: readingMargins + promptMargins),
            .init(item: prompt, isAssignment: true, margins: promptMargins),
            .init(item: podcast, isAssignment: false, margins: podMargins),
        ], madeOn: Date(timeIntervalSince1970: 1_797_595_200))
    }

    func testAssignmentFirstThenCollectionOrderAndReadingOrderWithin() {
        let page = page()
        XCTAssertEqual(page.sections.map(\.itemId), ["prompt", "klein", "pod"])
        XCTAssertEqual(page.sections[1].entries.map(\.marginId), ["k1", "k2"], "reading order, by where each sits")
        XCTAssertEqual(EssayPage.heading(page.sections[0]), "The assignment: Essay 2 prompt")
        XCTAssertEqual(EssayPage.heading(page.sections[1]), "Klein 2015, Memory and the self")
        XCTAssertEqual(page.marginCount, 4)
        XCTAssertEqual(page.sourceCount, 3)
    }

    func testWordsAreTheListenersOwnNeverTheTidyText() {
        let entries = page().sections[1].entries
        XCTAssertEqual(entries[0].words, "This is the opposite of what Parfit would predict.", "the listener's own edit wins")
        XCTAssertEqual(entries[1].words, "um start the second section here", "a cleanup is not the student's words")
        XCTAssertEqual(page().sections[0].entries[0].words, "I think the answer is no.", "a written Margin's own text")
    }

    func testTheListenersOwnFixWinsButATidyVersionNeverDoes() {
        let transcript = "um the self stays the same"
        var fixed = margin("f1", item: "r", at: 0, transcript: transcript, cleaned: "The self stays the same.",
                           display: "The self stays the same.")
        fixed.tidyDecision = MarginTidyDecision(choice: .usedTidy, source: nil, decidedAt: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(EssayPage.words(of: fixed), "The self stays the same.", "Fix the words (#5603) is their own text")
        var tidied = fixed
        tidied.tidyDecision = MarginTidyDecision(choice: .usedTidy, source: .onDeviceAI, decidedAt: Date(timeIntervalSince1970: 2))
        XCTAssertEqual(EssayPage.words(of: tidied), transcript, "a tidy version is not the student's words")
    }

    func testAMarginWithNoWordsIsLeftOffAndCountedNeverAPlaceholder() {
        let page = page()
        XCTAssertEqual(page.unwritten, ["k3"])
        XCTAssertFalse(page.sections.flatMap(\.entries).contains { $0.marginId == "k3" || $0.marginId == "k4" })
    }

    func testPassagesAndCitations() {
        let page = page()
        let klein = page.sections[1]
        XCTAssertEqual(klein.entries[0].passage, "Patients who lose their episodic memory still report a stable sense of who they are.")
        XCTAssertEqual(klein.entries[0].locator, .paragraph(2))
        XCTAssertEqual(EssayPage.citation(klein, klein.entries[0]), "Klein, para. 2")
        XCTAssertEqual(klein.reference, "Stan Klein. Klein 2015, Memory and the self.")
        let pod = page.sections[2]
        XCTAssertEqual(pod.entries[0].passage, "")
        XCTAssertEqual(EssayPage.citation(pod, pod.entries[0]), "Hard Fork, 12:40")
    }

    func testPDFPagesCountFromOne() {
        let text = "First page sentence. Here.\n\nSecond page has the claim we want."
        let document = StructuredDocument(
            extraction: .init(engine: "test", version: 1, sourceSHA256: nil, pageCount: 2, textSHA256: nil), text: text,
            segments: [
                .init(id: "a", role: .body, range: .init(start: 0, length: 27), pageIndex: 0),
                .init(id: "b", role: .body, range: .init(start: 28, length: text.count - 28), pageIndex: 1),
            ], markers: [])
        var paper = item("paper", "Parfit, Reasons and Persons", text: text, mediaType: "pdf")
        paper.documentStructure = PDFDocumentStructure(
            schemaVersion: "1", extractionEngine: .pdfKit, analysisStatus: .complete, pageCount: 2, analyzedPageCount: 2,
            tables: [], pageTitles: [], bibliography: PDFBibliography(authors: ["Derek Parfit"], year: 1984))
        let page = EssayPage.make(title: "T", sources: [.init(
            item: paper, isAssignment: false,
            margins: [margin("m", item: "paper", at: offset("claim", in: text), transcript: "Counterargument")],
            structured: document)], madeOn: Date())
        let section = page.sections[0]
        XCTAssertEqual(section.entries[0].locator, .page(2))
        XCTAssertEqual(EssayPage.citation(section, section.entries[0]), "Parfit (1984), p. 2")
        XCTAssertEqual(section.reference, "Derek Parfit (1984). Parfit, Reasons and Persons.")
    }

    func testNothingToWriteFromIsEmpty() {
        let page = EssayPage.make(title: "T", sources: [.init(item: item("a", "A", text: "x"), isAssignment: true, margins: [])], madeOn: Date())
        XCTAssertTrue(page.isEmpty)
    }

    func testParagraphNumbers() {
        let characters = Array("One.\n\n\nTwo.\nThree.")
        XCTAssertEqual(EssayPage.paragraphNumber(at: 0, in: characters), 1)
        XCTAssertEqual(EssayPage.paragraphNumber(at: 7, in: characters), 2)
        XCTAssertEqual(EssayPage.paragraphNumber(at: 12, in: characters), 3)
    }

    /// #6885: keep the assignment and a reading together under the name offered, which is the assignment's own, then make
    /// the page. Saved beside the files it came from, it must not offer to replace one of them.
    func testTheMadeFileNeverTakesTheAssignmentsName() {
        let titles = ["Klein 2015", "Essay 2 prompt"]
        let collection = AssignmentPick.suggestedName(titles: titles, assignmentIndex: 1)
        XCTAssertEqual(collection, "Essay 2 prompt")
        let made = madePage(title: collection, titles: titles).fileName
        XCTAssertEqual(made, "Essay 2 prompt (my Margins).docx")
    }

    func testFileNames() {
        let rows: [(title: String, sources: [String], expected: String)] = [
            ("Essay 2: Memory / self", [], "Essay 2- Memory - self (my Margins).docx"),
            ("  ", ["My page"], "My page (my Margins).docx"),
            // An earlier page brought back into the collection keeps its name; the next one counts up.
            ("Essay 2", ["Essay 2", "Essay 2 (my Margins)"], "Essay 2 (my Margins 2).docx"),
            ("Essay 2", ["essay 2 (MY MARGINS)"], "Essay 2 (my Margins 2).docx"),
            ("Essay 2", ["  Essay 2   (my Margins).docx "], "Essay 2 (my Margins 2).docx"),
            ("Essay 2", ["Essay 2 (my Margins)", "Essay 2 (my Margins 2)"], "Essay 2 (my Margins 3).docx"),
            ("Énoncé", ["E\u{301}nonce\u{301} (my Margins)"], "Énoncé (my Margins 2).docx"),
            ("A/B", ["A:B (my Margins)"], "A-B (my Margins 2).docx"),
            (String(repeating: "a", count: 200), [], String(repeating: "a", count: 120) + " (my Margins).docx"),
            (String(repeating: "a", count: 119) + " tail", [String(repeating: "a", count: 119) + " (my Margins)"],
             String(repeating: "a", count: 119) + " (my Margins 2).docx"),
        ]
        for row in rows {
            XCTAssertEqual(madePage(title: row.title, titles: row.sources).fileName, row.expected, "\(row.title) \(row.sources)")
        }
    }

    /// The names to avoid are every item kept together, the ones with no Margins on them too.
    private func madePage(title: String, titles: [String]) -> EssayPage {
        EssayPage.make(title: title, sources: titles.enumerated().map { index, name in
            .init(item: item("i\(index)", name, text: "x"), isAssignment: false, margins: [])
        }, madeOn: Date())
    }

    // MARK: - Keep together

    func testAssignmentGuessTable() {
        let rows: [(String, Bool)] = [
            ("Essay 2 prompt.docx", true), ("ASSIGNMENT_3.pdf", true), ("hw3.pdf", true), ("Rubric – final.docx", true),
            ("Énoncé du devoir.pdf", false), ("  Klein 2015  Memory.docx ", false), ("Prompted by grief.pdf", false),
            ("", false), ("syllabus", true), ("Questions for week 4.docx", true), ("Taskforce report.pdf", false),
        ]
        for (title, expected) in rows {
            XCTAssertEqual(AssignmentPick.looksLikeAssignment(title), expected, title)
        }
        let titles = ["Klein 2015.docx", "Parfit ch 10.pdf", "Essay_2   prompt.docx"]
        let index = AssignmentPick.assignmentIndex(titles: titles)
        XCTAssertEqual(index, 2)
        XCTAssertEqual(AssignmentPick.suggestedName(titles: titles, assignmentIndex: index), "Essay 2 prompt")
        XCTAssertEqual(AssignmentPick.suggestedName(titles: titles, assignmentIndex: nil), "Klein 2015")
        XCTAssertEqual(AssignmentPick.suggestedName(titles: [".pdf"], assignmentIndex: nil), "Assignment")
        XCTAssertEqual(AssignmentPick.ordered(titles, assignmentIndex: index), ["Essay_2   prompt.docx", "Klein 2015.docx", "Parfit ch 10.pdf"])
    }

    // MARK: - The stored mark

    func testAssignmentMarkIsOptionalForOlderRecordsAndClearsWhenItsItemLeaves() throws {
        let old = #"{"id":"c","name":"Course","itemIDs":["a","b"],"createdAt":0,"updatedAt":0}"#
        var collection = try JSONDecoder().decode(ItemCollection.self, from: Data(old.utf8))
        XCTAssertNil(collection.assignmentItemID)
        collection.assignmentItemID = "a"
        let saved = try JSONEncoder().encode(collection)
        // A build before #6007 decodes the same payload: its struct has no such key, and unknown keys are ignored.
        struct OldCollection: Decodable { let id: String; let name: String; let itemIDs: [String]; let createdAt: Date; let updatedAt: Date }
        XCTAssertEqual(try JSONDecoder().decode(OldCollection.self, from: saved).itemIDs, ["a", "b"])
        XCTAssertTrue(ItemCollection.isAssignment(itemId: "a", in: [collection]))
        XCTAssertFalse(ItemCollection.isAssignment(itemId: "b", in: [collection]))
        collection.itemIDs = ["b"]
        XCTAssertNil(collection.assignmentItemID)
    }

    // MARK: - The Word file

    func testWordFileHasEveryPartAndCarriesTheWordsQuotesAndCitations() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("page.docx")
        try EssayPageDocx.write(page(), to: url, locale: Locale(identifier: "en_GB"))
        XCTAssertTrue(EssayPageDocx.coreXML(page()).contains("<dc:title>Essay 2- Memory and the self (my Margins)</dc:title>"),
                      "brought back in, the page is listed under its own name, so the next one can avoid it (#6885)")
        let archive = try Archive(url: url, accessMode: .read)
        var parts: [String: String] = [:]
        for entry in archive {
            var data = Data()
            _ = try archive.extract(entry) { data.append($0) }
            parts[entry.path] = String(decoding: data, as: UTF8.self)
        }
        XCTAssertEqual(Set(parts.keys), ["[Content_Types].xml", "_rels/.rels", "word/_rels/document.xml.rels",
                                         "word/document.xml", "word/styles.xml", "docProps/core.xml"])
        for (path, xml) in parts {
            XCTAssertTrue(XMLParser(data: Data(xml.utf8)).parse(), "\(path) is well-formed XML")
        }
        let document = try XCTUnwrap(parts["word/document.xml"])
        XCTAssertTrue(document.contains("Essay 2: Memory and the self"))
        XCTAssertTrue(document.contains("The assignment: Essay 2 prompt"))
        XCTAssertTrue(document.contains("“Patients who lose their episodic memory still report a stable sense of who they are.”"))
        XCTAssertTrue(document.contains("Klein, para. 2"))
        XCTAssertTrue(document.contains("This is the opposite of what Parfit would predict."))
        XCTAssertTrue(document.contains("My notes · "))
        XCTAssertFalse(document.lowercased().contains(" ai "), "nothing in the file mentions AI")
        XCTAssertFalse(document.contains("Handoff"))
        XCTAssertFalse(document.contains("Start the second section here."), "never the tidy text")
    }

    func testEscapingKeepsTheXMLValid() {
        let escaped = EssayPageDocx.escape("A & B <c> \"d\" 'e'\u{0001}\tf")
        XCTAssertEqual(escaped, "A &amp; B &lt;c&gt; &quot;d&quot; &apos;e&apos; f")
        let xml = "<?xml version=\"1.0\"?><w:t xmlns:w=\"x\">\(escaped)</w:t>"
        XCTAssertTrue(XMLParser(data: Data(xml.utf8)).parse())
    }
}
