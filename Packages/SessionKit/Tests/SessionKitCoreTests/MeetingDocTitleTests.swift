import Foundation
import XCTest
@testable import SessionKit

/// #2998: Google Meet's long file names become short titles, and every other name is left as it is.
final class MeetingDocTitleTests: XCTestCase {
    private let gb = Locale(identifier: "en_GB")
    private let us = Locale(identifier: "en_US")

    func testGoogleMeetNamesBecomeShortTitles() {
        let rows: [(String, String)] = [
            ("Budget sync - 2026/12/03 10:00 GMT - Notes by Gemini", "Budget sync notes \u{00B7} 3 Dec"),
            ("Budget sync - 2026_12_03 10_00 GMT - Notes by Gemini.docx", "Budget sync notes \u{00B7} 3 Dec"),
            ("Budget sync - 2026-12-03 10.00 GMT - Notes by Gemini.pdf", "Budget sync notes \u{00B7} 3 Dec"),
            ("Budget sync - 2026.12.03 10:00 GMT - Notes by Gemini", "Budget sync notes \u{00B7} 3 Dec"),
            ("Design review - 2026/12/02 15:00 GMT - Transcript", "Design review \u{00B7} 2 Dec"),
            ("Design review - 2026_12_02 15_00 GMT - Transcript.docx", "Design review \u{00B7} 2 Dec"),
            ("Meeting started 2026/12/01 09:30 GMT - Notes by Gemini", "Meeting notes \u{00B7} 1 Dec"),
            ("Meeting started 2026_12_01 09_30 GMT - Notes by Gemini.docx", "Meeting notes \u{00B7} 1 Dec"),
            ("Standup - 2026/12/04 09:00 GMT+05:30 - Notes by Gemini", "Standup notes \u{00B7} 4 Dec"),
            ("Standup - 2026_12_04 09_00 GMT+05_30 - Notes by Gemini", "Standup notes \u{00B7} 4 Dec"),
            ("Standup - 2026/12/04 09:00 EST - Notes by Gemini", "Standup notes \u{00B7} 4 Dec"),
            ("Standup - 2026/12/04 09:00:15 PST - Transcript", "Standup \u{00B7} 4 Dec"),
            // A meeting name that holds " - " itself.
            ("Q4 - plan review - 2026/12/03 10:00 GMT - Notes by Gemini", "Q4 - plan review notes \u{00B7} 3 Dec"),
            ("  Budget sync - 2026/12/03 10:00 GMT - Notes by Gemini  ", "Budget sync notes \u{00B7} 3 Dec"),
            ("budget sync - 2026/12/03 10:00 gmt - notes by gemini", "budget sync notes \u{00B7} 3 Dec"),
        ]
        for (name, expected) in rows {
            XCTAssertEqual(MeetingDocTitle.shortTitle(forFileName: name, locale: gb), expected, name)
        }
    }

    func testTheDateFollowsTheListenersLocale() {
        let name = "Budget sync - 2026/12/03 10:00 GMT - Notes by Gemini"
        XCTAssertEqual(MeetingDocTitle.shortTitle(forFileName: name, locale: gb), "Budget sync notes \u{00B7} 3 Dec")
        XCTAssertEqual(MeetingDocTitle.shortTitle(forFileName: name, locale: us), "Budget sync notes \u{00B7} Dec 3")
    }

    func testAnyOtherNameIsLeftExactlyAsItIs() {
        let rows = [
            "essay.docx",
            "Budget sync notes",
            "Budget sync - Notes by Gemini",
            "Budget sync - 2026/12/03 - Notes by Gemini",
            "Budget sync - 2026/13/03 10:00 GMT - Notes by Gemini",
            "Budget sync - 2026/02/30 10:00 GMT - Notes by Gemini",
            "Budget sync - 2026/12/03 10:00 GMT - Notes by Someone",
            " - 2026/12/03 10:00 GMT - Notes by Gemini",
            "Budget sync - 2026/12/03 10:00 GMT - Notes by Gemini (1)",
            "GMT20261112-150000_Recording.transcript.vtt",
            "",
        ]
        for name in rows {
            XCTAssertNil(MeetingDocTitle.shortTitle(forFileName: name, locale: gb), name)
            XCTAssertEqual(MeetingDocTitle.title(forFileName: name, locale: gb), name)
        }
    }

    /// Word and PDF imports take the short title in the one place that titles a picked file.
    func testThePickedFileBuilderUsesTheShortTitleOnlyForGooglesNames() throws {
        let imported = ImportedSourceText(
            text: "Summary\nWe agreed.", documentStructure: nil, title: "Untitled document",
            paragraphs: [DocumentParagraph(text: "Summary", headingLevel: 1), DocumentParagraph(text: "We agreed.")])
        let meet = URL(fileURLWithPath: "/tmp/Budget sync - 2026_12_03 10_00 GMT - Notes by Gemini.docx")
        let built = try SourceFileItemBuilder.prepare(imported, fileURL: meet, itemId: "a", createdAt: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(built.item.title.hasPrefix("Budget sync notes \u{00B7} "), built.item.title)
        let other = URL(fileURLWithPath: "/tmp/essay.docx")
        let kept = try SourceFileItemBuilder.prepare(imported, fileURL: other, itemId: "b", createdAt: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(kept.item.title, "Untitled document")
    }
}
