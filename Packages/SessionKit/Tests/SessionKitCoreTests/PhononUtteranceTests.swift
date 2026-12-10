import XCTest
@testable import SessionKit

/// #5598: the chunk endings that made Phonon miss the end of its utterance, and their neighbours.
final class PhononUtteranceTests: XCTestCase {
    func testAFinalOneWordSentenceIsSpokenOnItsOwn() {
        let rows: [(String, [String])] = [
            // The owner's three reports, as the chunker left them: a list marker after the last sentence.
            ("explains settings and walks the listener through them. It changes nothing. B.",
             ["explains settings and walks the listener through them. It changes nothing.", "B."]),
            ("The rules are in the record under both dates (2026-10-20, 2026-11-02). C.",
             ["The rules are in the record under both dates (2026-10-20, 2026-11-02).", "C."]),
            ("run the one-hour check, then build #5107. My pick. 2.",
             ["run the one-hour check, then build #5107. My pick.", "2."]),
            // Other one-word endings that ran away on the Mac.
            ("under both dates (2026-10-20, 2026-11-02). No.", ["under both dates (2026-10-20, 2026-11-02).", "No."]),
            ("under both dates (2026-10-20, 2026-11-02). iv.", ["under both dates (2026-10-20, 2026-11-02).", "iv."]),
            ("under both dates (2026-10-20, 2026-11-02). B:", ["under both dates (2026-10-20, 2026-11-02).", "B:"]),
            ("under both dates (2026-10-20, 2026-11-02).\nB.", ["under both dates (2026-10-20, 2026-11-02).", "B."]),
            ("He asked twice. Go!", ["He asked twice.", "Go!"]),
            ("She said \"stop.\" Up?", ["She said \"stop.\"", "Up?"]),
            ("Done (see above.) Up.", ["Done (see above.)", "Up."]),
            ("First one. Second one.  Ok.  ", ["First one. Second one.", "Ok."]),
            ("see section 4.1. C.", ["see section 4.1.", "C."]),
            // The first piece keeps the chunk's own spacing and line breaks.
            ("One.\n\nTwo  words. B.", ["One.\n\nTwo  words.", "B."]),
        ]
        for (text, expected) in rows {
            XCTAssertEqual(PhononUtterance.pieces(of: text), expected, text)
        }
    }

    func testEverythingElseIsOneCall() {
        for text in [
            "It changes nothing.",
            "No.",
            "B.",
            "",
            "We keep plan B.",
            "It changes nothing. My pick.",
            "The value is 0.5 today.",
            "Version 2.0 shipped.",
            "Read section 3.2.",
            "See the U.S. office.",
            "See the U.S. now.",
            "That is, e.g. me.",
            "He came back. Twice.",
            // Punctuation alone: Phonon may say nothing for it, and silence would fail the output check.
            "Hello. \u{2014}.",
            "He paused. \u{2026}",
            "Hello. ...",
            "Done. \u{201D}",
            "It costs $3.50, then stops",
            "One sentence with no stop",
            String(repeating: "A long sentence goes on. ", count: 8) + "And ends here.",
        ] {
            XCTAssertEqual(PhononUtterance.pieces(of: text), text.isEmpty ? [""] : [text], text)
        }
    }

    func testSentencesSplitOnlyWhereWhitespaceFollows() {
        XCTAssertEqual(PhononUtterance.sentences(of: "A b. C d? E f! G 0.5 h.i j."), ["A b.", "C d?", "E f!", "G 0.5 h.i j."])
        XCTAssertEqual(PhononUtterance.sentences(of: "  \n "), [])
        XCTAssertEqual(PhononUtterance.sentences(of: "One.\n\nTwo."), ["One.", "Two."])
    }

    func testARenderThatRunsToTheEndOfItsBufferRanAway() {
        let rate = 24_000
        let silence = [Float](repeating: 0, count: rate / 2)
        let voice = (0..<rate).map { Float(sin(Double($0) * 2 * .pi * 180 / Double(rate)) * 0.3) }
        XCTAssertFalse(PhononUtterance.ranAway(silence + voice + silence, sampleRate: rate), "a finished utterance ends in silence")
        XCTAssertTrue(PhononUtterance.ranAway(silence + voice, sampleRate: rate), "the length cap cut it off mid-sound")
        XCTAssertTrue(PhononUtterance.ranAway(silence + voice + [Float](repeating: 0, count: rate / 20), sampleRate: rate),
                      "50 ms of quiet is a gap between noises, not Phonon's 0.6 s ending")
        XCTAssertFalse(PhononUtterance.ranAway(silence, sampleRate: rate), "silence is the silent-output check's to refuse")
        XCTAssertFalse(PhononUtterance.ranAway([], sampleRate: rate))
    }
}
