import Foundation
import XCTest
@testable import SessionKit

/// #5530: a footnote definition with a heading right under it (no blank line between) must end at the heading. The
/// import drops the `#` marks before the text is stored, and `FootnoteAnchors` runs a definition outside the notes
/// section to the next blank line, so the heading and its paragraph were read inside the note, mid-essay, and left
/// out at their own place. The import now keeps a blank line there. These run the real Markdown import and planner.
final class FootnoteHeadingBoundaryTests: XCTestCase {
    private typealias Planner = NarrationChunkPlanner

    /// The shape found on #5524: notes in the middle of the essay, the next section's heading right under the last one.
    private let essay = """
    # The essay

    The first claim needs a source.[^1] The second one does too.[^2] That is the whole argument.

    ## Footnotes

    [^1]: First note.
    [^2]: Second note.
    ## What it is missing
    The missing part is here.

    ## Provenance

    Where it came from.
    """

    private func parse(_ markdown: String, file: String = "essay.md") throws -> ParsedObsidianMarkdown {
        try ObsidianMarkdownParser.parse(fileName: file, contents: markdown)
    }

    private func note(_ label: String, in text: String) -> String? {
        FootnoteAnchors.find(in: text).first { $0.label == label }?.text
    }

    // MARK: The note's words

    func testNoteBeforeAHeadingKeepsOnlyItsOwnWords() throws {
        let text = try parse(essay).text
        XCTAssertEqual(note("1", in: text), "First note.")
        XCTAssertEqual(note("2", in: text), "Second note.")
    }

    func testTheSectionIsReadAtItsOwnPlaceAndNotInsideTheNote() throws {
        let text = try parse(essay).text
        let plan = Planner.articlePlan(text, asides: true)
        let notes = plan.chunks.filter { $0.footnote != nil }.map(\.text).joined(separator: " ")
        let body = plan.chunks.filter { $0.footnote == nil }.map(\.text).joined(separator: " ")
        XCTAssertTrue(notes.contains("Second note"), notes)
        for words in ["What it is missing", "The missing part is here"] {
            XCTAssertFalse(notes.contains(words), "read inside a note: \(words)")
            XCTAssertTrue(body.contains(words), "not read at its own place: \(words)")
        }
        // At its own place: after the notes chapter and before Provenance.
        let missing = try XCTUnwrap(body.range(of: "What it is missing"))
        let provenance = try XCTUnwrap(body.range(of: "Where it came from"))
        XCTAssertLessThan(missing.lowerBound, provenance.lowerBound)
    }

    func testTheHeadingStillStartsItsChapterAtItsOwnWords() throws {
        let parsed = try parse(essay)
        let heading = try XCTUnwrap(parsed.headings.first { $0.title == "What it is missing" })
        XCTAssertTrue(parsed.text.dropFirst(heading.startChar).hasPrefix("What it is missing\nThe missing part is here."))
    }

    // MARK: Neighbouring shapes

    /// Each row: the Markdown after one cited paragraph, the note's expected words, and words that must stay out of it.
    func testNeighbouringShapes() throws {
        let rows: [(name: String, tail: String, note: String, outside: String)] = [
            ("h1", "[^1]: A note.\n# Next part\nBody text.", "A note.", "Next part"),
            ("h3", "[^1]: A note.\n### Next part\nBody text.", "A note.", "Next part"),
            ("h6", "[^1]: A note.\n###### Next part\nBody text.", "A note.", "Next part"),
            ("CRLF", "[^1]: A note.\r\n## Next part\r\nBody text.", "A note.", "Next part"),
            ("lazy line, then heading", "[^1]: A note\nthat runs on.\n## Next part\nBody text.", "A note that runs on.", "Next part"),
            ("indented line, then heading", "[^1]: A note\n    indented more.\n## Next part\nBody text.", "A note indented more.", "Next part"),
            ("setext heading", "[^1]: A note.\nNext part\n---------\nBody text.", "A note.", "Next part"),
            ("heading with emphasis", "[^1]: A note.\n## *Next* part\nBody text.", "A note.", "Next part"),
            ("accented heading", "[^1]: A note.\n## Café notes\nBody text.", "A note.", "Café notes"),
            ("trailing spaces", "[^1]: A note.   \n## Next part   \nBody text.", "A note.", "Next part"),
        ]
        for row in rows {
            let markdown = "# Title\n\nA claim.[^1] More words.\n\n## Sources\n\n\(row.tail)\n\n## Last\n\nThe end.\n"
            let text = try parse(markdown).text
            let found = note("1", in: text)
            XCTAssertEqual(found, row.note, row.name)
            XCTAssertFalse(found?.contains(row.outside) ?? false, row.name)
        }
    }

    func testABoldLineUnderANoteIsLeftAsItWas() throws {
        // A bold-only line is a heading only when the text has no real ones, which the import learns later; under a
        // note it may as well be the note's own emphasis, so the stored text is unchanged there.
        let markdown = "A claim.[^1] More words.\n\n[^1]: A note.\n**Still the note**\n"
        XCTAssertEqual(try parse(markdown).text, "A claim.[^1] More words.\n\n[^1]: A note.\nStill the note")
    }

    // MARK: Texts without the shape are stored as before

    func testAHeadingUnderAnOrdinaryParagraphIsUnchanged() throws {
        let markdown = "# Title\n\nA paragraph.\n## Next part\nBody text.\n"
        XCTAssertEqual(try parse(markdown).text, "Title\n\nA paragraph.\nNext part\nBody text.")
    }

    func testAHeadingAfterABlankLineUnderANoteIsUnchanged() throws {
        let markdown = "A claim.[^1]\n\n[^1]: A note.\n\n## Next part\nBody text.\n"
        XCTAssertEqual(try parse(markdown).text, "A claim.[^1]\n\n[^1]: A note.\n\nNext part\nBody text.")
    }

    func testAHeadingAfterADefinitionInsideAFenceIsUnchanged() throws {
        let markdown = "Some code:\n\n```\n[^1]: not a note\n## not a heading break\n```\n"
        XCTAssertEqual(try parse(markdown).text, "Some code:\n\n```\n[^1]: not a note\nnot a heading break\n```")
    }

    func testAHeadingAfterAFenceThatHoldsADefinitionIsUnchanged() throws {
        let markdown = "Some code:\n\n```\n[^1]: not a note\n```\n## Next part\nBody text.\n"
        XCTAssertEqual(try parse(markdown).text, "Some code:\n\n```\n[^1]: not a note\n```\nNext part\nBody text.")
    }

    // MARK: Prepared audio

    func testThePlanMadeFromTheOldStoredTextIsNotTheNewOne() throws {
        let text = try parse(essay).text
        // What the import stored before #5530: no blank line between the last note and the heading.
        let old = text.replacingOccurrences(of: "Second note.\n\nWhat it is missing", with: "Second note.\nWhat it is missing")
        XCTAssertNotEqual(old, text)
        XCTAssertEqual(note("2", in: old), "Second note. What it is missing The missing part is here.")
        XCTAssertNotEqual(Planner.identity(ofArticle: old, asides: true), Planner.identity(ofArticle: text, asides: true))
        XCTAssertNotEqual(Planner.identity(ofArticle: old), Planner.identity(ofArticle: text))
        XCTAssertFalse(Planner.isIdentity(Planner.identity(ofArticle: old, asides: true), ofArticle: text))
    }
}
