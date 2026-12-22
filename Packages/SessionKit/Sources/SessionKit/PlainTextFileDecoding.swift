import Foundation

/// The one decoder for a `.txt` or `.md` file's bytes (#6457): the transcript rule, Add from Files, Open In, the Quick
/// Folder and the share sheet all read text through it, so a file never reads in one and fails in another.
///
/// The encoding is decided by how the bytes look, never by one failed attempt:
/// - A BOM says UTF-8 or UTF-16; what follows a UTF-16 BOM must read as text (a binary file or UTF-32 behind FF FE is
///   refused). UTF-16 with no BOM is read when the zero bytes of ASCII text all sit on one byte parity (Latin text).
///   UTF-16 with no BOM and few zero bytes (Chinese, Japanese, Korean) is not read: when it is shown to be so it is
///   refused rather than garbled, since which parity is which can't be told reliably.
/// - Otherwise the bytes are scanned as UTF-8 once. Valid UTF-8 reads as it is. A file whose valid multi-byte UTF-8
///   sequences outnumber its invalid bytes at least three to one, or whose valid three- and four-byte sequences are at
///   least as many as its invalid bytes, is UTF-8 with damage: only the bad bytes are repaired, each read as its
///   Windows-1252 character (U+FFFD for the five 1252 leaves undefined), never dropped, and a sequence cut off by the
///   end of the file is dropped. The rest of the file keeps every letter. Windows-1252 text almost never forms a valid
///   UTF-8 sequence by chance (it takes an accented capital followed by a symbol, such as "Ã©"), and a three-byte one
///   only as mojibake ("â€™"), so a single curly apostrophe next to one stray byte stays UTF-8.
/// - Chinese, Japanese or Korean UTF-16 with no BOM is refused only on evidence for that reading and against a Western
///   one (`looksLikeUnmarkedAsianUTF16`); when both are possible the file reads as Western text.
/// - Anything else is Windows-1252 (U+FFFD for a byte it leaves undefined), but only when at
///   most 30% of its bytes are above ASCII, as in Western text; a file of 32 bytes or more over that is refused, which
///   also refuses other legacy encodings (Cyrillic, CJK) instead of garbling them. Mac Roman can't be told from
///   Windows-1252 by its bytes, so it reads as Windows-1252 (a few accented letters change).
/// - A zero byte, or more than 5% control bytes other than tab, line feed, form feed, carriage return and escape,
///   outside UTF-16, is a binary file and is refused.
///
/// Not handled, by design: other code pages. Windows-1250 or 1251 text that is mostly ASCII reads as Windows-1252,
/// garbled; no detection is attempted.
///
/// Foundation-only: the share extension compiles this file itself.
public enum PlainTextFileDecoding {
    /// The largest text file the share extension reads: its memory is tight, so the transcript rule's 10 MB
    /// (`TranscriptImport.maximumBytes`). A test keeps the two equal, because the extension can't read `TranscriptImport`.
    public static let shareExtensionMaximumBytes = 10_000_000
    /// The largest text file the app reads: a generous ceiling, so a large dictionary or anthology still imports.
    public static let appMaximumBytes = 64_000_000

    /// The file's text, or nil when the bytes are not text this can read without garbling it. An empty file is "".
    public static func decode(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return decodeSingleByteFamily(bytes[3...]) }
        if bytes.starts(with: [0xFF, 0xFE]) { return decodeMarkedUTF16(bytes[2...], littleEndian: true) }
        if bytes.starts(with: [0xFE, 0xFF]) { return decodeMarkedUTF16(bytes[2...], littleEndian: false) }
        if let littleEndian = unmarkedUTF16Order(bytes[...]) { return decodeUTF16(bytes[...], littleEndian: littleEndian) }
        return decodeSingleByteFamily(bytes[...])
    }

    /// The bytes read as text whatever they hold, for the transcript rule: what `decode` reads, and otherwise the whole
    /// file as UTF-8, Windows-1252 or Latin-1, so a binary file simply has no timed lines.
    public static func anyText(_ data: Data) -> String {
        if let text = decode(data) { return text }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    private static func decodeSingleByteFamily(_ bytes: ArraySlice<UInt8>) -> String? {
        if looksBinary(bytes) { return nil }
        let scan = scanUTF8(bytes)
        let damagedUTF8 = scan.validMultiByte > 0
            && (scan.validMultiByte >= 3 * scan.invalidBytes || scan.validLongSequences >= scan.invalidBytes)
        if scan.invalidBytes == 0 || damagedUTF8 {
            return String(decoding: scan.repaired, as: UTF8.self)
        }
        if looksLikeUnmarkedAsianUTF16(bytes) { return nil }
        let highBytes = bytes.reduce(0) { $0 + ($1 >= 0x80 ? 1 : 0) }
        if bytes.count >= 32, Double(highBytes) > 0.3 * Double(bytes.count) { return nil }
        var text = String.UnicodeScalarView()
        for byte in bytes { text.append(windows1252Scalar(byte)) }
        return String(text)
    }

    /// Windows-1252's character for a byte: ASCII as it is, 0xA0-0xFF as the Latin-1 letter of the same number, 0x80-0x9F
    /// from the code page, and the five bytes it leaves undefined (81, 8D, 8F, 90, 9D) as U+FFFD, never as an invisible
    /// control character.
    static func windows1252Scalar(_ byte: UInt8) -> Unicode.Scalar {
        guard (0x80...0x9F).contains(byte) else { return Unicode.Scalar(byte) }
        let table: [UInt32] = [
            0x20AC, 0xFFFD, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0xFFFD, 0x017D, 0xFFFD,
            0xFFFD, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0xFFFD, 0x017E, 0x0178,
        ]
        return Unicode.Scalar(table[Int(byte) - 0x80]) ?? "\u{FFFD}"
    }

    /// One pass over the bytes as UTF-8: the count of valid multi-byte sequences, the count of bytes that are not
    /// valid UTF-8, and the bytes with each invalid one repaired (`windows1252Scalar`).
    private static func scanUTF8(
        _ bytes: ArraySlice<UInt8>
    ) -> (validMultiByte: Int, validLongSequences: Int, invalidBytes: Int, repaired: [UInt8]) {
        var valid = 0
        var validLong = 0
        var invalid = 0
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var index = bytes.startIndex
        while index < bytes.endIndex {
            let lead = bytes[index]
            if lead < 0x80 { out.append(lead); index += 1; continue }
            let length = sequenceLength(bytes, at: index)
            if length > 1 {
                out.append(contentsOf: bytes[index..<(index + length)])
                valid += 1
                if length >= 3 { validLong += 1 }
                index += length
            } else if let cut = truncatedTail(bytes, at: index), cut >= 2 {
                // A sequence cut off by the end of the file (an em dash's first two bytes, say): dropped, the rest stays
                // UTF-8. It still counts as invalid, so it never tips a Windows-1252 file into UTF-8.
                invalid += 1
                index = bytes.endIndex
            } else {
                invalid += 1
                out.append(contentsOf: String(Character(windows1252Scalar(lead))).utf8)
                index += 1
            }
        }
        return (valid, validLong, invalid, out)
    }

    /// The length of the well-formed UTF-8 sequence at `index` (Unicode Table 3-7), or 0 when there is none.
    private static func sequenceLength(_ bytes: ArraySlice<UInt8>, at index: Int) -> Int {
        let lead = bytes[index]
        let length: Int
        var secondRange: ClosedRange<UInt8> = 0x80...0xBF
        switch lead {
        case 0xC2...0xDF: length = 2
        case 0xE0: length = 3; secondRange = 0xA0...0xBF
        case 0xE1...0xEC, 0xEE...0xEF: length = 3
        case 0xED: length = 3; secondRange = 0x80...0x9F
        case 0xF0: length = 4; secondRange = 0x90...0xBF
        case 0xF1...0xF3: length = 4
        case 0xF4: length = 4; secondRange = 0x80...0x8F
        default: return 0
        }
        guard index + length <= bytes.endIndex else { return 0 }
        guard secondRange.contains(bytes[index + 1]) else { return 0 }
        for offset in 2..<length where !(0x80...0xBF).contains(bytes[index + offset]) { return 0 }
        return length
    }

    /// The number of bytes left when the file ends inside a well-formed sequence's beginning, or nil.
    private static func truncatedTail(_ bytes: ArraySlice<UInt8>, at index: Int) -> Int? {
        let lead = bytes[index]
        let length: Int
        var secondRange: ClosedRange<UInt8> = 0x80...0xBF
        switch lead {
        case 0xC2...0xDF: length = 2
        case 0xE0: length = 3; secondRange = 0xA0...0xBF
        case 0xE1...0xEC, 0xEE...0xEF: length = 3
        case 0xED: length = 3; secondRange = 0x80...0x9F
        case 0xF0: length = 4; secondRange = 0x90...0xBF
        case 0xF1...0xF3: length = 4
        case 0xF4: length = 4; secondRange = 0x80...0x8F
        default: return nil
        }
        let left = bytes.endIndex - index
        guard left < length else { return nil }
        if left >= 2, !secondRange.contains(bytes[index + 1]) { return nil }
        if left >= 3, !(0x80...0xBF).contains(bytes[index + 2]) { return nil }
        return left
    }

    /// Outside UTF-16: in the first 4,096 bytes a zero byte, or more than 5% control bytes other than tab, line feed,
    /// form feed, carriage return and escape. Text editors write none of those; pictures and archives are full of them.
    private static func looksBinary(_ bytes: ArraySlice<UInt8>) -> Bool {
        let sample = bytes.prefix(4_096)
        guard !sample.isEmpty else { return false }
        if sample.contains(0) { return true }
        let controls = sample.reduce(0) { count, byte in
            let isControl = (byte < 0x20 && byte != 0x09 && byte != 0x0A && byte != 0x0C && byte != 0x0D && byte != 0x1B) || byte == 0x7F
            return count + (isControl ? 1 : 0)
        }
        return Double(controls) > 0.05 * Double(sample.count)
    }

    /// Chinese, Japanese or Korean UTF-16 with no BOM, decided on evidence for that reading, never on a count of
    /// suspicious bytes. Both must hold:
    /// 1. It reads as Asian UTF-16: an even number of bytes, 16 or more (eight characters; a shorter file can't be told),
    ///    and in one byte order no lone surrogate and 90% or more of its characters in the CJK, kana, Hangul, full-width
    ///    or CJK punctuation blocks (`asianBlocks`).
    /// 2. It can't be Western text: read as Windows-1252 it has a control byte other than tab, line feed, form feed and
    ///    carriage return, or no space, tab or line break at all.
    /// When both readings are possible the file is Western text and imports: a refused Western file is the common harm
    /// (audits on 19f6fe4 and 1f67e0e). Pairs of Latin letters are CJK ideographs as UTF-16 ("our new spa café" reads
    /// as eight of them), so 1 alone never refuses a file. A short CJK file whose bytes happen to hold a space, tab or
    /// line break and no control byte reads as Windows-1252, garbled; with a BOM it reads.
    private static func looksLikeUnmarkedAsianUTF16(_ bytes: ArraySlice<UInt8>) -> Bool {
        guard bytes.count >= 16, bytes.count % 2 == 0 else { return false }
        let sample: [UInt8] = Array(bytes.prefix(1_000))
        if readsAsWesternText(sample) { return false }
        return readsAsAsianUTF16(sample, littleEndian: true) || readsAsAsianUTF16(sample, littleEndian: false)
    }

    /// Western text has a space, tab or line break, and no other control byte.
    private static func readsAsWesternText(_ sample: [UInt8]) -> Bool {
        var spaced = false
        for byte in sample {
            if byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D {
                spaced = true
            } else if (byte < 0x20 && byte != 0x0C) || byte == 0x7F {
                return false
            }
        }
        return spaced
    }

    /// The blocks Chinese, Japanese and Korean text is written in: Hangul Jamo, the CJK punctuation of General
    /// Punctuation (dashes, quotes, ellipsis), CJK radicals, CJK symbols, kana, Bopomofo, Hangul compatibility Jamo,
    /// ideographs (with extension A and the compatibility block), Hangul syllables, vertical and full-width forms.
    private static let asianBlocks: [ClosedRange<UInt16>] = [
        0x1100...0x11FF, 0x2010...0x2027, 0x2030...0x203B, 0x2E80...0x2FDF, 0x3000...0x31FF, 0x3400...0x4DBF,
        0x4E00...0x9FFF, 0xA960...0xA97F, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF,
    ]

    /// The sample read as UTF-16 in one byte order has no lone surrogate and 90% or more of its characters in `asianBlocks`
    /// (a surrogate pair, an ideograph outside the basic plane, counts as one of them).
    private static func readsAsAsianUTF16(_ sample: [UInt8], littleEndian: Bool) -> Bool {
        var units: [UInt16] = []
        var index = 0
        while index + 1 < sample.count {
            let first = UInt16(sample[index])
            let second = UInt16(sample[index + 1])
            units.append(littleEndian ? first | second << 8 : first << 8 | second)
            index += 2
        }
        guard !units.isEmpty else { return false }
        var asian = 0
        var position = 0
        while position < units.count {
            let unit = units[position]
            if (0xD800...0xDBFF).contains(unit) {
                if position + 1 == units.count { break } // the sample ends inside a pair
                guard (0xDC00...0xDFFF).contains(units[position + 1]) else { return false }
                asian += 2
                position += 2
                continue
            }
            if (0xDC00...0xDFFF).contains(unit) { return false }
            if asianBlocks.contains(where: { $0.contains(unit) }) { asian += 1 }
            position += 1
        }
        return Double(asian) >= 0.9 * Double(units.count)
    }

    /// UTF-16 with no BOM: 30% or more of the first 1,000 bytes are zero, and every zero is on even offsets
    /// (big-endian ASCII) or every zero is on odd offsets (little-endian ASCII). Nil when it doesn't look so.
    private static func unmarkedUTF16Order(_ bytes: ArraySlice<UInt8>) -> Bool? {
        let sample = bytes.prefix(1_000)
        guard sample.count >= 2 else { return nil }
        var evenZeros = 0
        var oddZeros = 0
        for (offset, byte) in sample.enumerated() where byte == 0 {
            if offset % 2 == 0 { evenZeros += 1 } else { oddZeros += 1 }
        }
        guard Double(evenZeros + oddZeros) >= 0.3 * Double(sample.count) else { return nil }
        if evenZeros == 0 { return true }
        if oddZeros == 0 { return false }
        return nil
    }

    /// UTF-16 after its BOM, or nil when what follows is not text: more than 5% of its characters are control characters
    /// other than tab, line feed, form feed, carriage return and escape, or unpaired surrogates. A binary file that starts
    /// with FF FE or FE FF, and UTF-32 LE (FF FE 00 00, every other character U+0000), are refused, not read.
    private static func decodeMarkedUTF16(_ bytes: ArraySlice<UInt8>, littleEndian: Bool) -> String? {
        let text = decodeUTF16(bytes, littleEndian: littleEndian)
        var bad = 0
        var total = 0
        for scalar in text.unicodeScalars {
            total += 1
            let value = scalar.value
            let isControl = (value < 0x20 && value != 0x09 && value != 0x0A && value != 0x0C && value != 0x0D && value != 0x1B)
                || value == 0x7F
            if isControl || value == 0xFFFD { bad += 1 }
        }
        return Double(bad) > 0.05 * Double(total) ? nil : text
    }

    private static func decodeUTF16(_ bytes: ArraySlice<UInt8>, littleEndian: Bool) -> String {
        var units: [UInt16] = []
        units.reserveCapacity(bytes.count / 2)
        var iterator = bytes.makeIterator()
        while let first = iterator.next(), let second = iterator.next() {
            units.append(littleEndian ? UInt16(first) | UInt16(second) << 8 : UInt16(first) << 8 | UInt16(second))
        }
        return String(decoding: units, as: UTF16.self)
    }
}

/// A text file that was not added, and the plain sentence that says why (#6457). Both the app and the share extension
/// say it, instead of Foundation's encoding error or the share's generic line.
public struct PlainTextFileRefusal: Error, LocalizedError, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Bytes `PlainTextFileDecoding.decode` won't read without garbling: binary, or an encoding it doesn't read.
        case unreadable
        /// Over a size limit, in MB.
        case tooLarge(megabytes: Int)
        /// Over the share extension's limit; the app itself takes more.
        case tooLargeToShare(megabytes: Int)
    }

    public let kind: Kind
    public let shownName: String?

    public init(_ kind: Kind, fileName: String?) {
        self.kind = kind
        let cleaned = (fileName ?? "").unicodeScalars
            .map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        shownName = cleaned.isEmpty ? nil : (cleaned.count > 60 ? String(cleaned.prefix(59)) + "\u{2026}" : cleaned)
    }

    public var errorDescription: String? {
        let name = shownName.map { "\u{201C}\($0)\u{201D}" } ?? "This text file"
        switch kind {
        case .unreadable:
            return "\(name) uses a text encoding Spoken Margins can't read. Save it as UTF-8 and try again."
        case .tooLarge(let megabytes):
            return "\(name) is larger than \(megabytes) MB, so nothing was added."
        case .tooLargeToShare(let megabytes):
            return "\(name) is larger than \(megabytes) MB, so it can't be shared to Spoken Margins. Open Spoken Margins and add it with Add, then Files."
        }
    }
}
