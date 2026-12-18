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
