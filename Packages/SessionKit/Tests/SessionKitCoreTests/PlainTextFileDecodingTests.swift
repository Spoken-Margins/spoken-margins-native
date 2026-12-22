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

    // Second review (#6457): a bad byte in UTF-8 text is never silently dropped. 0xA0-0xFF is its Windows-1252 letter,
    // 0x80-0x9F its Windows-1252 punctuation, an undefined one U+FFFD; a sequence cut off at the end of the file goes.
    func testValidUTF8WithAStrayLatin1LetterKeepsTheLetter() {
        XCTAssertEqual(PlainTextFileDecoding.decode(Data(utf8Body.utf8) + Data(" caf".utf8) + Data([0xE9]) + Data(" est".utf8)),
                       utf8Body + " caf\u{E9} est")
        XCTAssertEqual(PlainTextFileDecoding.decode(Data(utf8Body.utf8) + Data(" M".utf8) + Data([0xFC]) + Data("ller".utf8)),
                       utf8Body + " M\u{FC}ller")
        XCTAssertEqual(PlainTextFileDecoding.decode(Data(utf8Body.utf8) + Data([0xFF]) + Data(" end".utf8)), utf8Body + "\u{FF} end")
    }

    func testAnUndefinedWindows1252ByteBecomesAReplacementCharacterNeverAnInvisibleOne() {
        for byte: UInt8 in [0x81, 0x8D, 0x8F, 0x90, 0x9D] {
            XCTAssertEqual(PlainTextFileDecoding.decode(Data(utf8Body.utf8) + Data([byte]) + Data("x".utf8)), utf8Body + "\u{FFFD}x", "\(byte)")
        }
    }

    func testASequenceCutOffAtTheEndOfTheFileIsDroppedAndTheRestStaysUTF8() {
        // An em dash (E2 80 94) cut after two bytes, and a four-byte emoji cut after three.
        XCTAssertEqual(PlainTextFileDecoding.decode(Data(utf8Body.utf8) + Data([0xE2, 0x80])), utf8Body)
        XCTAssertEqual(PlainTextFileDecoding.decode(Data(utf8Body.utf8) + Data([0xF0, 0x9F, 0x98])), utf8Body)
    }

    /// A stated limit, not a fix: Windows-1250 or 1251 text that is mostly ASCII reads as Windows-1252, garbled. Before
    /// #6457 it did not import at all. No detection of other code pages is attempted.
    func testMostlyASCIIWindows1250And1251ReadAsWindows1252Garbled() {
        let polish: [UInt8] = Array("A Polish word in an English note: Za".utf8) + [0xBF, 0xF3, 0xB3, 0xE6] + Array(" and more English.".utf8)
        XCTAssertEqual(PlainTextFileDecoding.decode(Data(polish)), "A Polish word in an English note: Za\u{BF}\u{F3}\u{B3}\u{E6} and more English.")
        let russian: [UInt8] = Array("Name: ".utf8) + [0xC8, 0xE2, 0xE0, 0xED] + Array(", city: Boston, and a lot more English text here.".utf8)
        XCTAssertEqual(PlainTextFileDecoding.decode(Data(russian)), "Name: \u{C8}\u{E2}\u{E0}\u{ED}, city: Boston, and a lot more English text here.")
    }

    func testValidUTF8WithAStrayNoBreakSpaceAndEllipsis() {
        let data = Data(utf8Body.utf8) + Data([0xA0, 0x85])
        XCTAssertEqual(PlainTextFileDecoding.decode(data), utf8Body + "\u{A0}\u{2026}")
    }

    func testMostlyASCIIWindows1252WithAFewAccentsReadsAsWindows1252() {
        // Built in steps: one long `+` chain of arrays is more than the type checker will solve in time.
        var bytes: [UInt8] = Array("The menu: caf".utf8)
        bytes += [0xE9]
        bytes += Array(" and cr".utf8)
        bytes += [0xE8]
        bytes += Array("me br".utf8)
        bytes += [0xFB]
        bytes += Array("l".utf8)
        bytes += [0xE9]
        bytes += Array("e, all day.".utf8)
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

    /// Audit on 19f6fe4 (#6457): a short Western file whose bytes on one parity were all ASCII letters, or letters and
    /// Windows-1252 punctuation, looked like the high bytes of Chinese UTF-16 (a-z sit in 4E-9F, curly quotes and dashes in
    /// 80-9F) and was refused. Short files of every kind, as a table.
    func testShortWesternFilesReadAsWindows1252NeverAsAsianUTF16() {
        let phrases: [String] = [
            "our new spa caf\u{E9}", "cat sun fun run big red hat Sm\u{F6}rg\u{E5}sbord", "pi\u{F1}ata, jalape\u{F1}o.",
            "it\u{2019}s fine\u{2026} don\u{2019}t", "\u{201C}Okay\u{201D} \u{2013} no\u{2026} we\u{2019}re", "\u{2018}no\u{2019}.", "Zo\u{EB}\u{2019}s",
            "2 p\u{E2}t\u{E9}s\n1 d\u{EE}ner\n", "\u{C8}ve a p\u{E2}t\u{E9}s b\u{E9}b\u{E9}s", "10 000 \u{20AC} 200 300 \u{20AC} 2000\n",
            "\u{E9}", "a\u{E9}", "caf\u{E9}", "na\u{EF}ve", "Zo\u{EB} ok", "fun caf\u{E9}", "our caf\u{E9}",
        ]
        for phrase in phrases {
            let data: Data = phrase.data(using: .windowsCP1252)!
            XCTAssertEqual(PlainTextFileDecoding.decode(data), phrase, phrase)
        }
    }

    /// Generated Western text of 1 to 64 bytes (words, digits, prices, curly quotes, dashes, ellipsis, accented letters
    /// and capitals, joined by spaces, tabs, commas and line breaks): none is refused or changed. Files of 32 bytes or
    /// more with over 30% non-ASCII bytes are left out: the 30% rule refuses those on purpose.
    func testGeneratedShortWesternTextIsNeverRefused() {
        let tokens: [String] = [
            "2", "10", "300", "0,50", "1.", "3/4", "100%", "(1)", "2000", "\u{20AC}5", "\u{A3}3", "caf\u{E9}", "p\u{E2}t\u{E9}s",
            "\u{C8}ve", "\u{C7}a", "d\u{EE}ner", "na\u{EF}ve", "Zo\u{EB}\u{2019}s", "jalape\u{F1}o", "\u{D6}lm\u{FC}hle", "\u{2014}",
            "\u{2013}", "\u{2026}", "\u{201C}Okay\u{201D}", "\u{2018}no\u{2019}", "it\u{2019}s", "our", "new", "spa", "the", "menu",
            "B\u{E9}b\u{E9}", "\u{C9}t\u{E9}", "x", "\u{C0} la", "N\u{B0}3",
        ]
        let separators: [String] = [" ", " ", " ", "\n", ", ", "\t", "\r\n"]
        var seed: UInt64 = 6460
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        var checked = 0
        for _ in 0..<4_000 {
            var text: String = tokens[next(tokens.count)]
            let more: Int = next(16)
            for _ in 0..<more { text += separators[next(separators.count)] + tokens[next(tokens.count)] }
            guard let data = text.data(using: .windowsCP1252), data.count <= 64 else { continue }
            let highBytes: Int = data.filter { $0 >= 0x80 }.count
            if data.count >= 32 && Double(highBytes) > 0.3 * Double(data.count) { continue }
            checked += 1
            XCTAssertEqual(PlainTextFileDecoding.decode(data), text, text)
        }
        XCTAssertGreaterThan(checked, 1_000)
    }

    /// Siblings named by the audits: what follows a UTF-16 BOM must be text, and one valid curly apostrophe next to one
    /// stray byte stays UTF-8.
    func testABinaryFileOrUTF32BehindAUTF16BOMIsRefused() {
        let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52]
        var behindLittle: [UInt8] = [0xFF, 0xFE]
        behindLittle += png
        var behindBig: [UInt8] = [0xFE, 0xFF]
        behindBig += png
        XCTAssertNil(PlainTextFileDecoding.decode(Data(behindLittle)))
        XCTAssertNil(PlainTextFileDecoding.decode(Data(behindBig)))
        var utf32: [UInt8] = [0xFF, 0xFE, 0x00, 0x00]
        for scalar in "hello there".unicodeScalars {
            let value: UInt32 = scalar.value
            utf32 += [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), 0x00, 0x00]
        }
        XCTAssertNil(PlainTextFileDecoding.decode(Data(utf32)))
    }

    func testOneValidCurlyApostropheAndOneStrayByteStayUTF8() {
        var bytes: [UInt8] = Array("don\u{2019}t stop".utf8)
        bytes += [0x92]
        bytes += Array("s end".utf8)
        XCTAssertEqual(PlainTextFileDecoding.decode(Data(bytes)), "don\u{2019}t stop\u{2019}s end")
    }

    func testShortASCIIUTF8AndUTF16FilesRead() {
        let rows: [(String, Data, String)] = [
            ("empty", Data(), ""),
            ("one ASCII byte", Data([0x61]), "a"),
            ("odd ASCII", Data("dog cat".utf8), "dog cat"),
            ("one high byte", Data([0xE9]), "\u{E9}"),
            ("UTF-8", Data("caf\u{E9}".utf8), "caf\u{E9}"),
            ("UTF-8 with BOM", Data([0xEF, 0xBB, 0xBF, 0xC3, 0xA9]), "\u{E9}"),
            ("UTF-16 LE with BOM", utf16("hi", littleEndian: true, bom: true), "hi"),
            ("UTF-16 BE with BOM", utf16("\u{E9}", littleEndian: false, bom: true), "\u{E9}"),
            ("UTF-16 LE without BOM", utf16("hi", littleEndian: true, bom: false), "hi"),
            ("UTF-16 BE without BOM", utf16("hey", littleEndian: false, bom: false), "hey"),
        ]
        for (name, data, text) in rows {
            XCTAssertEqual(PlainTextFileDecoding.decode(data), text, name)
        }
    }

    /// Eight characters (16 bytes) are enough to refuse: Chinese, Japanese with kana, Korean with a space.
    func testEightOrMoreAsianCharactersInUTF16WithoutABOMAreRefused() {
        let words: [String] = [
            "\u{6211}\u{662F}\u{5B66}\u{751F}\u{4ECA}\u{5929}\u{4E0B}\u{96E8}",
            "\u{65E5}\u{672C}\u{8A9E}\u{306E}\u{6587}\u{7AE0}\u{3067}\u{3059}\u{3002}",
            "\u{C548}\u{B155}\u{D558}\u{C138}\u{C694} \u{AC10}\u{C0AC}\u{D569}\u{B2C8}\u{B2E4}",
        ]
        for word in words {
            for littleEndian in [true, false] {
                XCTAssertNil(PlainTextFileDecoding.decode(utf16(word, littleEndian: littleEndian, bom: false)), "\(word) \(littleEndian)")
                XCTAssertEqual(PlainTextFileDecoding.decode(utf16(word, littleEndian: littleEndian, bom: true)), word)
            }
        }
    }

    /// A stated limit, not a fix: fewer than eight Asian characters with no BOM (under 16 bytes) are not detected and
    /// read as Windows-1252, garbled, as before #6457's audit fix. With a BOM they read.
    func testFewerThanEightAsianCharactersWithoutABOMAreAStatedLimit() {
        let words: [String] = [
            "\u{65E5}\u{672C}\u{8A9E}", "\u{6771}\u{4EAC}\u{90FD}", "\u{D55C}\u{AD6D}\u{C5B4}", "\u{3053}\u{3093}\u{306B}\u{3061}\u{306F}",
        ]
        for word in words {
            for littleEndian in [true, false] {
                XCTAssertNotNil(PlainTextFileDecoding.decode(utf16(word, littleEndian: littleEndian, bom: false)), word)
                XCTAssertEqual(PlainTextFileDecoding.decode(utf16(word, littleEndian: littleEndian, bom: true)), word)
            }
        }
    }

    /// The share extension can't read `TranscriptImport`, so its text cap is its own constant, kept equal here. The app
    /// takes far more (second review): a large dictionary or anthology still imports.
    func testTheShareExtensionCapIsTheTranscriptCapAndTheAppTakesMore() {
        XCTAssertEqual(PlainTextFileDecoding.shareExtensionMaximumBytes, TranscriptImport.maximumBytes)
        XCTAssertEqual(PlainTextFileDecoding.appMaximumBytes, 64_000_000)
    }

    /// A refused text file says why in a plain sentence, in the app and in the share extension alike.
    func testARefusedTextFileSaysWhyInAPlainSentence() {
        XCTAssertEqual(PlainTextFileRefusal(.unreadable, fileName: "notes.txt").errorDescription,
                       "\u{201C}notes.txt\u{201D} uses a text encoding Spoken Margins can't read. Save it as UTF-8 and try again.")
        XCTAssertEqual(PlainTextFileRefusal(.tooLarge(megabytes: 64), fileName: "big.txt").errorDescription,
                       "\u{201C}big.txt\u{201D} is larger than 64 MB, so nothing was added.")
        XCTAssertTrue((PlainTextFileRefusal(.tooLargeToShare(megabytes: 10), fileName: nil).errorDescription ?? "")
            .hasPrefix("This text file is larger than 10 MB, so it can't be shared"))
        let odd = PlainTextFileRefusal(.unreadable, fileName: "a\nb\t" + String(repeating: "n", count: 200)).errorDescription ?? ""
        XCTAssertFalse(odd.contains("\n") || odd.contains("\t"))
        XCTAssertFalse(ListenerErrorText.looksLikeCodeOrDump(odd))
    }

    func testCJKInUTF8IsRead() {
        let cjk = "\u{65E5}\u{672C}\u{8A9E}\u{306E}\u{30C6}\u{30AD}\u{30B9}\u{30C8}"
        XCTAssertEqual(PlainTextFileDecoding.decode(Data(cjk.utf8)), cjk)
    }

    func testLatin1BytesWindows1252LeavesUndefinedStillRead() {
        // 0x81 is undefined in Windows-1252: it reads as U+FFFD, never as an invisible control character (second review).
        let data = Data([0x43, 0x61, 0x66, 0xE9, 0x20, 0x81, 0x0A, 0x41])
        XCTAssertEqual(PlainTextFileDecoding.decode(data), "Caf\u{E9} \u{FFFD}\nA")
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
