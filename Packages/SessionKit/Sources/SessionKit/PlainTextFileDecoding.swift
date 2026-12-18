import Foundation

/// The one decoder for a `.txt` or `.md` file's bytes (#6457): the transcript rule, Add from Files, Open In, the Quick
/// Folder and the share sheet all read text through it, so a file never reads in one and fails in another.
///
/// UTF-8 (with or without a BOM), UTF-16 (a BOM, or no BOM when the zero bytes of ASCII text all sit on one byte
/// parity), and otherwise Windows-1252, which is what older Windows tools write. Windows-1252 leaves five bytes
/// undefined; a file with one reads as ISO Latin-1. Mac Roman can't be told from Windows-1252 by its bytes, so it
/// reads as Windows-1252 (a few accented letters change). Moved here from `TranscriptImport` unchanged.
///
/// Foundation-only: the share extension compiles this file itself.
public enum PlainTextFileDecoding {
    /// The file's text, or nil when the bytes are not text (a picture, an archive or other binary file named `.txt`),
    /// which is refused as before. An empty file is empty text.
    public static func decode(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        if isUTF16(bytes) { return anyText(data) }
        return looksBinary(bytes) ? nil : anyText(data)
    }

    /// The bytes read as text whatever they hold. The transcript rule uses this: a binary file finds no timed lines.
    public static func anyText(_ data: Data) -> String {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return decodeUTF8OrLegacy(Data(bytes.dropFirst(3))) }
        if bytes.starts(with: [0xFF, 0xFE]) { return decodeUTF16(bytes.dropFirst(2), littleEndian: true) }
        if bytes.starts(with: [0xFE, 0xFF]) { return decodeUTF16(bytes.dropFirst(2), littleEndian: false) }
        if let littleEndian = unmarkedUTF16Order(bytes) { return decodeUTF16(bytes[...], littleEndian: littleEndian) }
        return decodeUTF8OrLegacy(data)
    }

    private static func isUTF16(_ bytes: [UInt8]) -> Bool {
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return false }
        return bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) || unmarkedUTF16Order(bytes) != nil
    }

    /// Not UTF-16, and in the first 4,096 bytes a zero byte, or more than 5% control bytes other than tab, line feed,
    /// form feed, carriage return and escape. Text editors write none of those; pictures and archives are full of them.
    private static func looksBinary(_ bytes: [UInt8]) -> Bool {
        let sample = bytes.prefix(4_096)
        guard !sample.isEmpty else { return false }
        if sample.contains(0) { return true }
        let allowed: Set<UInt8> = [0x09, 0x0A, 0x0C, 0x0D, 0x1B]
        let controls = sample.filter { ($0 < 0x20 && !allowed.contains($0)) || $0 == 0x7F }.count
        return Double(controls) > 0.05 * Double(sample.count)
    }

    private static func decodeUTF8OrLegacy(_ data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    /// UTF-16 with no BOM: 30% or more of the first 1,000 bytes are zero, and every zero is on even offsets
    /// (big-endian ASCII) or every zero is on odd offsets (little-endian ASCII). Nil when it doesn't look so.
    private static func unmarkedUTF16Order(_ bytes: [UInt8]) -> Bool? {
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
