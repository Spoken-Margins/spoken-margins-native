import Foundation
import XCTest
@testable import SessionKit

/// #6457: one decoder for a `.txt` or `.md` file's bytes, shared by the transcript rule, Add from Files, Open In,
/// the Quick Folder and the share sheet. A table of neighbouring inputs, per AGENTS.md's parsing rule.
final class PlainTextFileDecodingTests: XCTestCase {
    private let words = "Caf\u{E9} \u{201C}hi\u{201D}\nline two"

    private func utf16(_ text: String, littleEndian: Bool, bom: Bool) -> Data {
        var bytes: [UInt8] = bom ? (littleEndian ? [0xFF, 0xFE] : [0xFE, 0xFF]) : []
        for unit in text.utf16 {
            let low = UInt8(unit & 0xFF), high = UInt8(unit >> 8)
            bytes += littleEndian ? [low, high] : [high, low]
        }
        return Data(bytes)
    }

    func testEveryTextEncodingATextEditorWritesReadsAsTheSameWords() {
        let rows: [(String, Data)] = [
            ("UTF-8", Data(words.utf8)),
            ("UTF-8 with BOM", Data([0xEF, 0xBB, 0xBF]) + Data(words.utf8)),
            ("UTF-16 LE with BOM", utf16(words, littleEndian: true, bom: true)),
            ("UTF-16 BE with BOM", utf16(words, littleEndian: false, bom: true)),
            ("UTF-16 LE without BOM", utf16(words, littleEndian: true, bom: false)),
            ("UTF-16 BE without BOM", utf16(words, littleEndian: false, bom: false)),
            // Windows-1252: é is E9, the curly quotes are 93 and 94.
            ("Windows-1252", Data([0x43, 0x61, 0x66, 0xE9, 0x20, 0x93, 0x68, 0x69, 0x94, 0x0A] + Array("line two".utf8))),
        ]
        for (name, data) in rows {
            XCTAssertEqual(PlainTextFileDecoding.decode(data), words, name)
        }
    }

    // Review rows (#6457): a UTF-8 file with a stray byte is repaired byte by byte, never re-read whole as Windows-1252.
    private let utf8Body = "caf\u{E9} \u{2014} na\u{EF}ve r\u{E9}sum\u{E9}, cr\u{E8}me br\u{FB}l\u{E9}e"

    func testValidUTF8WithOneStrayWindowsApostropheKeepsEveryOtherLetter() {
        let data = Data(utf8Body.utf8) + Data([0x92]) + Data("s end".utf8)
        XCTAssertEqual(PlainTextFileDecoding.decode(data), utf8Body + "\u{2019}s end")
    }

    func testValidUTF8WithOneByteThatIsNothingDropsOnlyThatByte() {
        let data = Data(utf8Body.utf8) + Data([0xFF]) + Data(" end".utf8)
        XCTAssertEqual(PlainTextFileDecoding.decode(data), utf8Body + " end")
    }

    func testValidUTF8WithAStrayNoBreakSpaceAndEllipsis() {
        let data = Data(utf8Body.utf8) + Data([0xA0, 0x85])
        XCTAssertEqual(PlainTextFileDecoding.decode(data), utf8Body + "\u{A0}\u{2026}")
    }

    func testMostlyASCIIWindows1252WithAFewAccentsReadsAsWindows1252() {
        let bytes: [UInt8] = Array("The menu: caf".utf8) + [0xE9] + Array(" and cr".utf8) + [0xE8] + Array("me br".utf8) + [0xFB]
            + Array("l".utf8) + [0xE9] + Array("e, all day.".utf8)
        XCTAssertEqual(PlainTextFileDecoding.decode(Data(bytes)), "The menu: caf\u{E9} and cr\u{E8}me br\u{FB}l\u{E9}e, all day.")
    }

    func testPureWindows1252FrenchReadsAsWindows1252() {
        let french = "\u{C9}t\u{E9} \u{E0} c\u{F4}t\u{E9} de la for\u{EA}t, o\u{F9} l\u{2019}on a d\u{E9}j\u{E0} mang\u{E9} \u{AB} na\u{EF}vement \u{BB}."
        let data = french.data(using: .windowsCP1252)!
        XCTAssertEqual(PlainTextFileDecoding.decode(data), french)
    }

    func testCJKUTF16WithoutABOMIsRefusedRatherThanGarbled() {
        let cjk = String(repeating: "\u{65E5}\u{672C}\u{8A9E}\u{306E}\u{30C6}\u{30AD}\u{30B9}\u{30C8}\u{3067}\u{3059}\u{3002}", count: 6)
        XCTAssertNil(PlainTextFileDecoding.decode(utf16(cjk, littleEndian: true, bom: false)))
        XCTAssertNil(PlainTextFileDecoding.decode(utf16(cjk, littleEndian: false, bom: false)))
        // With a BOM it is read.
        XCTAssertEqual(PlainTextFileDecoding.decode(utf16(cjk, littleEndian: true, bom: true)), cjk)
        XCTAssertEqual(PlainTextFileDecoding.decode(utf16(cjk, littleEndian: false, bom: true)), cjk)
    }

    func testKanaAndHangulUTF16WithoutABOMAreRefusedToo() {
        let kana = String(repeating: "\u{3053}\u{308C}\u{306F}\u{3072}\u{3089}\u{304C}\u{306A}\u{306E}\u{3076}\u{3093}\u{3057}\u{3087}\u{3046}\u{3067}\u{3059}", count: 4)
        let hangul = String(repeating: "\u{C548}\u{B155}\u{D558}\u{C138}\u{C694} \u{D55C}\u{AD6D}\u{C5B4} \u{BB38}\u{C11C}\u{C785}\u{B2C8}\u{B2E4}. ", count: 4)
        for (name, text) in [("kana", kana), ("hangul", hangul)] {
            for littleEndian in [true, false] {
                XCTAssertNil(PlainTextFileDecoding.decode(utf16(text, littleEndian: littleEndian, bom: false)), "\(name) \(littleEndian)")
            }
        }
    }

    func testLongWestern1252AndASCIIAreNotTakenForAsianUTF16() {
        let english = String(repeating: "The quick brown fox jumps over the lazy dog, and then naps. ", count: 20)
        XCTAssertEqual(PlainTextFileDecoding.decode(Data(english.utf8)), english)
        let french = String(repeating: "\u{C9}t\u{E9} \u{E0} c\u{F4}t\u{E9} de la for\u{EA}t, d\u{E9}j\u{E0} mang\u{E9}. ", count: 20)
        XCTAssertEqual(PlainTextFileDecoding.decode(french.data(using: .windowsCP1252)!), french)
    }

    /// The share extension can't read `TranscriptImport`, so the text cap is its own constant, kept equal here.
    func testTheTextCapIsTheTranscriptCap() {
        XCTAssertEqual(PlainTextFileDecoding.maximumBytes, TranscriptImport.maximumBytes)
    }

    func testCJKInUTF8IsRead() {
        let cjk = "\u{65E5}\u{672C}\u{8A9E}\u{306E}\u{30C6}\u{30AD}\u{30B9}\u{30C8}"
        XCTAssertEqual(PlainTextFileDecoding.decode(Data(cjk.utf8)), cjk)
    }

    func testLatin1BytesWindows1252LeavesUndefinedStillRead() {
        // 0x81 is undefined in Windows-1252, so the file reads as ISO Latin-1.
        let data = Data([0x43, 0x61, 0x66, 0xE9, 0x20, 0x81, 0x0A, 0x41])
        XCTAssertEqual(PlainTextFileDecoding.decode(data), "Caf\u{E9} \u{81}\nA")
    }

    func testMacRomanIsReadAsWindows1252BecauseNothingInTheBytesSaysWhichItIs() {
        // Mac Roman é is 0x8E, which Windows-1252 reads as Ž. The file is added, with that letter changed; recorded, not guessed.
        XCTAssertEqual(PlainTextFileDecoding.decode(Data([0x43, 0x61, 0x66, 0x8E])), "Caf\u{17D}")
    }

    func testAnEmptyFileIsEmptyTextNotARefusal() {
        XCTAssertEqual(PlainTextFileDecoding.decode(Data()), "")
        XCTAssertEqual(PlainTextFileDecoding.decode(Data([0xEF, 0xBB, 0xBF])), "")
    }

    func testABinaryFileNamedTxtIsStillRefused() {
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
                            0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x08, 0x06, 0x00, 0x00, 0x00, 0x5C, 0x72, 0xA8]
        let zip: [UInt8] = [0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x06, 0x00, 0x08, 0x00, 0x00, 0x00, 0x21, 0x00, 0xDF, 0xA4]
        let controls = [UInt8](repeating: 0x01, count: 20) + Array("abc".utf8) + [UInt8](repeating: 0x07, count: 20)
        for (name, bytes) in [("png", png), ("zip", zip), ("controls", controls), ("NUL in UTF-8", Array("hello\u{0}world, this is otherwise text".utf8))] {
            XCTAssertNil(PlainTextFileDecoding.decode(Data(bytes)), name)
        }
    }

    func testTabsFormFeedsAndCarriageReturnsAreText() {
        XCTAssertEqual(PlainTextFileDecoding.decode(Data("a\tb\r\nc\u{0C}d".utf8)), "a\tb\r\nc\u{0C}d")
    }

    /// The transcript rule keeps its own behaviour: it never refuses bytes, it reads them and finds no cues.
    func testTheTranscriptRuleReadsThroughTheSameDecoder() {
        for data in [Data(words.utf8), utf16(words, littleEndian: true, bom: true), Data([0x43, 0x61, 0x66, 0xE9])] {
            XCTAssertEqual(TranscriptImport.decode(data), PlainTextFileDecoding.decode(data))
        }
        XCTAssertEqual(TranscriptImport.decode(Data([0x61, 0x00, 0x00, 0x62])), "a\u{0}\u{0}b")
    }
}
