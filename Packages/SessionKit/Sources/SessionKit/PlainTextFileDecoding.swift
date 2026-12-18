import Foundation

/// The one decoder for a `.txt` or `.md` file's bytes (#6457): the transcript rule, Add from Files, Open In, the Quick
/// Folder and the share sheet all read text through it, so a file never reads in one and fails in another.
///
/// The encoding is decided by how the bytes look, never by one failed attempt:
/// - A BOM says UTF-8 or UTF-16. UTF-16 with no BOM is read when the zero bytes of ASCII text all sit on one byte
///   parity (Latin text). UTF-16 with no BOM and few zero bytes (Chinese, Japanese, Korean) is not read: when it looks
///   so it is refused rather than garbled, since which parity is which can't be told reliably.
/// - Otherwise the bytes are scanned as UTF-8 once. Valid UTF-8 reads as it is. A file whose valid multi-byte UTF-8
///   sequences outnumber its invalid bytes at least three to one is UTF-8 with damage: only the bad bytes are
///   repaired (Windows-1252 punctuation and the no-break space are kept, anything else is dropped), and the rest of
///   the file keeps every letter. Windows-1252 text almost never forms a valid UTF-8 sequence by chance (it takes an
///   accented capital followed by a symbol, such as "Ã©"), so three to one leaves a wide margin either way.
/// - Bytes that look like Chinese, Japanese or Korean UTF-16 with no BOM (`looksLikeUnmarkedAsianUTF16`) are refused.
/// - Anything else is Windows-1252 (ISO Latin-1 when a byte Windows-1252 leaves undefined appears), but only when at
///   most 30% of its bytes are above ASCII, as in Western text; a file of 32 bytes or more over that is refused, which
///   also refuses other legacy encodings (Cyrillic, CJK) instead of garbling them. Mac Roman can't be told from
///   Windows-1252 by its bytes, so it reads as Windows-1252 (a few accented letters change).
/// - A zero byte, or more than 5% control bytes other than tab, line feed, form feed, carriage return and escape,
///   outside UTF-16, is a binary file and is refused.
///
/// Foundation-only: the share extension compiles this file itself.
public enum PlainTextFileDecoding {
    /// The largest text file read: the transcript rule's 10 MB (`TranscriptImport.maximumBytes`), for every text file
    /// on every way in. A test keeps the two equal, because the share extension can't read `TranscriptImport`.
    public static let maximumBytes = 10_000_000

    /// The file's text, or nil when the bytes are not text this can read without garbling it. An empty file is "".
    public static func decode(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return decodeSingleByteFamily(bytes[3...]) }
        if bytes.starts(with: [0xFF, 0xFE]) { return decodeUTF16(bytes[2...], littleEndian: true) }
        if bytes.starts(with: [0xFE, 0xFF]) { return decodeUTF16(bytes[2...], littleEndian: false) }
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
        if scan.invalidBytes == 0 || (scan.validMultiByte > 0 && scan.validMultiByte >= 3 * scan.invalidBytes) {
            return String(decoding: scan.repaired, as: UTF8.self)
        }
        if looksLikeUnmarkedAsianUTF16(bytes) { return nil }
        let highBytes = bytes.reduce(0) { $0 + ($1 >= 0x80 ? 1 : 0) }
        if bytes.count >= 32, Double(highBytes) > 0.3 * Double(bytes.count) { return nil }
        let data = Data(bytes)
        return String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1)
    }

    /// One pass over the bytes as UTF-8: the count of valid multi-byte sequences, the count of bytes that are not
    /// valid UTF-8, and the bytes with each invalid one repaired (`repairByte`).
    private static func scanUTF8(_ bytes: ArraySlice<UInt8>) -> (validMultiByte: Int, invalidBytes: Int, repaired: [UInt8]) {
        var valid = 0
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
                index += length
            } else {
                invalid += 1
                out.append(contentsOf: repairByte(lead))
                index += 1
            }
        }
        return (valid, invalid, out)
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

    /// A byte that is not UTF-8 inside UTF-8 text: the Windows-1252 punctuation it most likely was, or nothing.
    private static func repairByte(_ byte: UInt8) -> [UInt8] {
        let scalar: Unicode.Scalar?
        switch byte {
        case 0x80: scalar = "\u{20AC}"
        case 0x85: scalar = "\u{2026}"
        case 0x91: scalar = "\u{2018}"
        case 0x92: scalar = "\u{2019}"
        case 0x93: scalar = "\u{201C}"
        case 0x94: scalar = "\u{201D}"
        case 0x95: scalar = "\u{2022}"
        case 0x96: scalar = "\u{2013}"
        case 0x97: scalar = "\u{2014}"
        case 0x99: scalar = "\u{2122}"
        case 0xA0: scalar = "\u{A0}"
        default: scalar = nil
        }
        guard let scalar else { return [] }
        return Array(String(Character(scalar)).utf8)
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

    /// Chinese, Japanese or Korean UTF-16 with no BOM. Each character's high byte sits on one byte parity and comes from a
    /// small set (00, 30-33 for kana and punctuation, 4E-9F for CJK ideographs, AC-D7 for Hangul, FF for full-width
    /// forms); in single-byte text both parities look alike. So either signal, in a 1,000-byte sample:
    /// - one parity is 95% or more from that set and the other at least 15 points less (ideographs, Hangul), or
    /// - one parity's commonest byte is from that set and is 40% or more of it, over twice the other parity's commonest
    ///   (kana, whose high byte is 30).
    /// Western text has neither: its letters a-z are in 4E-9F, but its spaces and capitals are not, on both parities.
    private static func looksLikeUnmarkedAsianUTF16(_ bytes: ArraySlice<UInt8>) -> Bool {
        let sample = bytes.prefix(1_000)
        guard sample.count >= 16 else { return false }
        func isAsianHighByte(_ byte: UInt8) -> Bool {
            byte == 0x00 || (0x30...0x33).contains(byte) || (0x4E...0x9F).contains(byte) || (0xAC...0xD7).contains(byte) || byte == 0xFF
        }
        var hits = [0, 0]
        var counts = [0, 0]
        var frequency = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 2)
        for (offset, byte) in sample.enumerated() {
            counts[offset % 2] += 1
            frequency[offset % 2][Int(byte)] += 1
            if isAsianHighByte(byte) { hits[offset % 2] += 1 }
        }
        let share = [Double(hits[0]) / Double(counts[0]), Double(hits[1]) / Double(counts[1])]
        if max(share[0], share[1]) >= 0.95 && abs(share[0] - share[1]) >= 0.15 { return true }
        for parity in 0...1 {
            let top = frequency[parity].indices.max { frequency[parity][$0] < frequency[parity][$1] } ?? 0
            let topShare = Double(frequency[parity][top]) / Double(counts[parity])
            let otherTopShare = Double(frequency[1 - parity].max() ?? 0) / Double(counts[1 - parity])
            if isAsianHighByte(UInt8(top)), topShare >= 0.4, topShare > 2 * otherTopShare { return true }
        }
        return false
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
