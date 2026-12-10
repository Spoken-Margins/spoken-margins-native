import XCTest
import SessionKit

/// #4956 named the export choices in plain words; #5605 cut the captions from the screen and folded the Contents picker
/// into two switches. These pin the words both export screens show or read to VoiceOver, and how saved values read.
final class ExportOptionWordsTests: XCTestCase {
    func testFormatWords() {
        XCTAssertEqual(ExportFormatChoice.heading, "Format")
        XCTAssertEqual(ExportFormatChoice.allCases.map(\.label), ["Markdown", "JSON"])
        XCTAssertEqual(ExportFormatChoice.allCases.map(\.rawValue), ["markdown", "json"])
        XCTAssertEqual(ExportFormatChoice.markdown.footnote, "For notes apps and AI chats.")
        XCTAssertEqual(ExportFormatChoice.json.footnote, "For scripts. Spoken Margins can't import it back.")
        XCTAssertEqual(
            ExportFormatChoice.markdown.caption,
            "A text file with headings, for notes apps such as Obsidian, or to paste into an AI chat."
        )
        // JSON is not a backup: nothing imports it and no recording goes in it.
        for words in [ExportFormatChoice.json.caption, ExportFormatChoice.json.footnote] {
            XCTAssertTrue(words.contains("can't import it back"))
            XCTAssertFalse(words.lowercased().contains("backup"))
        }
    }

    func testToggleWords() {
        let expected: [(ExportToggle, String, String, String)] = [
            (.sourceText, "Source Text", "The full text of the article, PDF or document.", "text.justify.left"),
            (.spokenNoteText, "Spoken Note Text", "Your note's own words, from each recording.", "waveform"),
            (.sourceLink, "Source Link", "The web address, and a PDF's citation, so you can find the original.", "link"),
            (.listeningMap, "Listening Map", "The source's overview and chapters.", "map"),
            (.margins, "Margins",
             "What you said or wrote, each with what you were hearing. Includes Margins on summaries and AI replies.",
             "text.alignleft"),
            (.reflections, "Summaries and AI Replies", "Summaries and pasted AI answers from Reflect on this session.", "sparkles")
        ]
        XCTAssertEqual(ExportToggle.allCases.count, expected.count)
        for (toggle, title, hint, symbol) in expected {
            XCTAssertEqual(toggle.title, title)
            XCTAssertEqual(toggle.hint, hint, title)
            XCTAssertEqual(toggle.symbolName, symbol, title)
        }
        XCTAssertEqual(ExportToggle.screenOrder, [.margins, .reflections, .sourceLink, .listeningMap])
        XCTAssertEqual(ExportScreenWords.batchHeading, "What to Include")
        XCTAssertEqual(ExportScreenWords.batchJumpHint, "Jumps to What to Include and the Export button.")
    }

    func testTheFifthRowFollowsTheItem() {
        XCTAssertEqual(ExportSourceTextRow.sourceText(available: true).toggles, [.sourceText])
        // A podcast or audio file draws no Source Text row, instead of a dimmed one with two sentences (#5605).
        XCTAssertEqual(ExportSourceTextRow.sourceText(available: false).toggles, [])
        XCTAssertEqual(ExportSourceTextRow.spokenNoteText.toggles, [.spokenNoteText])
        XCTAssertEqual(ExportSourceTextRow.sourceTextAndSpokenNote(showsSpokenNote: false).toggles, [.sourceText])
        XCTAssertEqual(ExportSourceTextRow.sourceTextAndSpokenNote(showsSpokenNote: true).toggles, [.sourceText, .spokenNoteText])
    }

    func testNoShownWordIsAnInternalName() {
        var shown: [String] = [ExportFormatChoice.heading, ExportScreenWords.batchHeading, ExportScreenWords.batchJumpHint]
        shown += ExportFormatChoice.allCases.flatMap { [$0.label, $0.caption, $0.footnote] }
        shown += ExportToggle.allCases.flatMap { [$0.title, $0.hint] }
        let banned = ["AI Handoff", "Archive", "Turns", "Interjection", "Native audio", "bounded", "Scope",
                      "Included Material"]
        for text in shown {
            for word in banned {
                XCTAssertFalse(text.localizedCaseInsensitiveContains(word), "\"\(text)\" says \"\(word)\"")
            }
        }
    }

    func testSavedValuesRead() {
        let scopes: [(String, ExportContents)] = [
            ("original", .noMargins), ("source_only", .noMargins),
            ("source_interjections", .myMargins), ("original_with_interjections", .myMargins),
            ("full_session", .everything), ("", .everything), ("unknown", .everything)
        ]
        for (stored, read) in scopes {
            XCTAssertEqual(ExportContents(storedScope: stored), read, stored)
        }
        let formats: [(String, ExportFormatChoice)] = [
            ("markdown", .markdown), ("json", .json), ("", .markdown), ("unknown", .markdown)
        ]
        for (stored, shown) in formats {
            XCTAssertEqual(ExportFormatChoice(storedFormat: stored), shown, stored)
        }
    }

    func testTheTwoSwitchesShowWhatTheStoredValuesExport() {
        // First run: everything, both on.
        XCTAssertEqual(
            ExportInclusion.shown(storedScope: "full_session", storedMargins: true, storedReflections: true),
            ExportInclusion(margins: true, reflections: true)
        )
        // An older build's No Margins with Margins on: Margins shows off.
        XCTAssertEqual(
            ExportInclusion.shown(storedScope: "original", storedMargins: true, storedReflections: true),
            ExportInclusion(margins: false, reflections: false)
        )
        // An older build's My Margins with AI on: AI shows off, Margins on.
        XCTAssertEqual(
            ExportInclusion.shown(storedScope: "source_interjections", storedMargins: true, storedReflections: true),
            ExportInclusion(margins: true, reflections: false)
        )
        XCTAssertEqual(
            ExportInclusion.shown(storedScope: "full_session", storedMargins: false, storedReflections: true),
            ExportInclusion(margins: false, reflections: true)
        )
        // Every flip writes everything with the two booleans as given.
        for margins in [false, true] {
            for reflections in [false, true] {
                let stored = ExportInclusion.write(margins: margins, reflections: reflections)
                XCTAssertEqual(stored.scope, "full_session")
                XCTAssertEqual(stored.margins, margins)
                XCTAssertEqual(stored.reflections, reflections)
                XCTAssertEqual(
                    ExportInclusion.shown(storedScope: stored.scope, storedMargins: stored.margins, storedReflections: stored.reflections),
                    ExportInclusion(margins: margins, reflections: reflections)
                )
            }
        }
    }
}
