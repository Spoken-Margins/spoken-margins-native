import Foundation
import XCTest
import SessionKit
@testable import SessionKitFeeds

/// #4342: the note a Margin becomes in Zotero, and how the app reads a note's words back.
final class ZoteroNoteBodyTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let recorded = Date(timeIntervalSince1970: 1_795_305_600) // 2026-11-22 00:00 UTC

    private func margin(words: String = "Ask Lena whether the mouse result held up.", passage: String = "The vagus route is the strongest evidence here.",
                        page: Int? = 14, written: Bool = false, recordedAt: Date? = nil) -> ZoteroMargin {
        ZoteroMargin(sessionId: "s1", marginId: "m1", itemId: "pdf", words: words, passage: passage, page: page,
                     isWritten: written, recordedAt: recordedAt ?? recorded)
    }

    func testTheNoteAsTheDesignDrawsIt() {
        let body = ZoteroNoteBody(margin: margin(), timeZone: utc)
        let ref = ZoteroNoteBody.ref(sessionId: "s1", marginId: "m1")
        XCTAssertEqual(body.html, """
        <p><strong>p. 14</strong>: Ask Lena whether the mouse result held up.</p>
        <blockquote><p>The vagus route is the strongest evidence here.</p></blockquote>
        <p>Spoken Margin \u{00B7} 22 Nov 2026 \u{00B7} Spoken Margins ref \(ref)</p>
        """)
        XCTAssertEqual(body.plain, "p. 14 : Ask Lena whether the mouse result held up. The vagus route is the strongest evidence here. Spoken Margin \u{00B7} 22 Nov 2026 \u{00B7} Spoken Margins ref \(ref)")
        XCTAssertEqual(ref.count, 12)
        XCTAssertEqual(ref, String(ListeningEdition.digest("s1:m1").prefix(12)))
        XCTAssertEqual(ZoteroNoteBody.tag, "Spoken Margins")
    }

    func testMarginTextTable() {
        // No page: no "p." line.
        XCTAssertTrue(ZoteroNoteBody(margin: margin(page: nil), timeZone: utc).html.hasPrefix("<p>Ask Lena"))
        // No passage: no blockquote.
        XCTAssertFalse(ZoteroNoteBody(margin: margin(passage: "  \n"), timeZone: utc).html.contains("blockquote"))
        // Written, and no date.
        let written = ZoteroNoteBody(margin: ZoteroMargin(sessionId: "s1", marginId: "m1", itemId: "pdf", words: "w", passage: "",
                                                          page: nil, isWritten: true, recordedAt: nil), timeZone: utc)
        XCTAssertTrue(written.html.hasSuffix("<p>Written Margin \u{00B7} Spoken Margins ref \(ZoteroNoteBody.ref(sessionId: "s1", marginId: "m1"))</p>"))
        // Markup characters and line breaks.
        let escaped = ZoteroNoteBody(margin: margin(words: "a < b & \"c\" > d\nnext\r\nthird", passage: "x <script>"), timeZone: utc)
        XCTAssertTrue(escaped.html.contains("a &lt; b &amp; &quot;c&quot; &gt; d<br>next<br>third"), escaped.html)
        XCTAssertTrue(escaped.html.contains("x &lt;script&gt;"))
        XCTAssertTrue(escaped.plain.contains("a < b & \"c\" > d next third"), escaped.plain)
        // 60,000 characters: cut at 20,000, ending "…".
        let long = ZoteroNoteBody(margin: margin(words: String(repeating: "w", count: 60_000), passage: ""), timeZone: utc)
        let words = long.html.components(separatedBy: "</strong>: ")[1].components(separatedBy: "</p>")[0]
        XCTAssertEqual(words.count, 20_000)
        XCTAssertTrue(words.hasSuffix("\u{2026}"))
        XCTAssertEqual(ZoteroNoteBody.cut(String(repeating: "w", count: 20_000)).count, 20_000, "exactly at the limit is kept whole")
    }

    func testTheDigestIsTheSameInEveryLocaleAndSeesOnlyWords() {
        let one = ZoteroNoteBody(margin: margin(), timeZone: utc)
        // The date is formatted en_US_POSIX, whatever the phone's language (two "locales" give one digest).
        let formatter = ZoteroNoteBody.dateText(recorded, timeZone: utc)
        XCTAssertEqual(formatter, "22 Nov 2026")
        let again = ZoteroNoteBody(margin: margin(), timeZone: utc)
        XCTAssertEqual(one.digest, again.digest)
        XCTAssertNotEqual(one.digest, ZoteroNoteBody(margin: margin(words: "Ask Lena whether the rat result held up."), timeZone: utc).digest)
        XCTAssertNotEqual(one.digest, ZoteroNoteBody(margin: margin(page: 15), timeZone: utc).digest, "a moved page updates the note")
        XCTAssertNotEqual(one.digest, ZoteroNoteBody(margin: margin(written: true), timeZone: utc).digest)
        // Zotero's own rewrite of the markup says the same words.
        let rewritten = "<div data-schema-version=\"9\">" + one.html.replacingOccurrences(of: "\n", with: "") + "</div>"
        XCTAssertEqual(ListeningEdition.digest(ZoteroNotePlainText.plain(rewritten)), one.digest)
    }

    func testPlainText() {
        let rows: [(String, String)] = [
            ("<p>a</p><p>b</p>", "a b"),
            ("a&amp;b &lt;c&gt; &quot;d&quot; &#39;e&#39; &#x41; &nbsp;f", "a&b <c> \"d\" 'e' A f"),
            ("caf\u{00E9} &hellip;", "caf\u{00E9} \u{2026}"),
            ("AT&T & co &unknown; &#xZZ;", "AT&T & co &unknown; &#xZZ;"),
            ("<br/>  x \n\t y  ", "x y"),
            ("", ""),
        ]
        for (html, expected) in rows { XCTAssertEqual(ZoteroNotePlainText.plain(html), expected, html) }
    }

    func testRefIsReadOnlyAsTheAppWritesIt() {
        let ref = "0123456789ab"
        XCTAssertEqual(ZoteroNoteBody.ref(inPlainText: "Yes. Spoken Margin \u{00B7} Spoken Margins ref \(ref)"), ref)
        XCTAssertEqual(ZoteroNoteBody.ref(inPlainText: ZoteroNoteBody(margin: margin(), timeZone: utc).plain),
                       ZoteroNoteBody.ref(sessionId: "s1", marginId: "m1"))
        XCTAssertNil(ZoteroNoteBody.ref(inPlainText: "Yes"))
        XCTAssertNil(ZoteroNoteBody.ref(inPlainText: "Spoken Margins ref \(ref)0"), "a longer hex run is another ref")
        XCTAssertNil(ZoteroNoteBody.ref(inPlainText: "ref \(ref)"), "only the app's own footer")
        XCTAssertNil(ZoteroNoteBody.ref(inPlainText: "Spoken Margins ref 0123"))
    }
}
