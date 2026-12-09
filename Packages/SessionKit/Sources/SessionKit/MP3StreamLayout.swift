import Foundation

/// What a placement scan needs to know about an MP3 episode to turn byte offsets into exact playback times without
/// downloading the whole file (#6017). Only constant-bitrate MPEG layer III is placeable: there an offset's time is
/// (offset − first audio byte) × 8 ÷ bitrate, to within one frame. The web mirror is
/// `Web/src/shared/landmark/mp3-layout.ts`.
public struct MP3StreamLayout: Equatable, Sendable {
    public struct FrameHeader: Equatable, Sendable {
        public let bitrate: Int
        public let sampleRate: Int
        public let samplesPerFrame: Int
        public let length: Int
        public let isMPEG1: Bool
        public let isMono: Bool

        /// Bitrate, sample rate and frame shape: what must stay the same through a constant-bitrate file.
        public func agrees(with other: FrameHeader) -> Bool {
            bitrate == other.bitrate && sampleRate == other.sampleRate && samplesPerFrame == other.samplesPerFrame
        }
    }

    public enum Encoding: String, Equatable, Sendable {
        case constant
        case variable
    }

    /// The first byte of playable audio: after any ID3v2 tag and any Xing/Info/VBRI header frame.
    public let audioStart: Int
    public let header: FrameHeader
    public let encoding: Encoding

    public var bytesPerSecond: Double { Double(header.bitrate) / 8 }

    public func seconds(atByte offset: Int) -> Double {
        Double(offset - audioStart) / bytesPerSecond
    }

    public func byte(atSeconds seconds: Double) -> Int {
        audioStart + Int((max(0, seconds) * bytesPerSecond).rounded(.down))
    }

    /// Reads the layout from the first bytes of the file (64 KB is plenty unless the ID3 tag holds big pictures;
    /// `requiredPrefix` then says how many bytes to fetch instead).
    public static func parse(prefix bytes: [UInt8]) -> ParseResult {
        var start = 0
        if bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            let size = Int(bytes[6] & 0x7F) << 21 | Int(bytes[7] & 0x7F) << 14 | Int(bytes[8] & 0x7F) << 7
                | Int(bytes[9] & 0x7F)
            start = 10 + size + (bytes[5] & 0x10 != 0 ? 10 : 0)
            if start + 4_096 > bytes.count { return .needsPrefix(start + 16_384) }
        }
        guard let first = firstFrame(in: bytes, from: start, limit: min(bytes.count, start + 8_192)) else {
            return .unsupported("no_mpeg_layer3_frame")
        }
        let header = first.header
        // Xing / Info / VBRI sit inside the first frame, after the side information.
        let sideInfo = header.isMPEG1 ? (header.isMono ? 17 : 32) : (header.isMono ? 9 : 17)
        let tagAt = first.offset + 4 + sideInfo
        let tag = ascii(bytes, at: tagAt, count: 4)
        let vbri = ascii(bytes, at: first.offset + 36, count: 4)
        if tag == "Xing" || vbri == "VBRI" {
            return .unsupported("variable_bitrate")
        }
        let audioStart = tag == "Info" ? first.offset + header.length : first.offset
        if tag == "Info" {
            guard let next = Self.header(in: bytes, at: audioStart), next.agrees(with: header) else {
                return .unsupported("info_frame_disagrees")
            }
        }
        return .layout(MP3StreamLayout(audioStart: audioStart, header: header, encoding: .constant))
    }

    public enum ParseResult: Equatable, Sendable {
        case layout(MP3StreamLayout)
        case needsPrefix(Int)
        case unsupported(String)
    }

    /// The first offset at or after `from` where two valid frame headers follow one another.
    public static func firstFrame(
        in bytes: [UInt8], from: Int, limit: Int? = nil
    ) -> (offset: Int, header: FrameHeader)? {
        let end = min(limit ?? bytes.count, bytes.count)
        var offset = max(0, from)
        while offset + 4 <= end {
            if let header = header(in: bytes, at: offset),
               let next = Self.header(in: bytes, at: offset + header.length),
               next.sampleRate == header.sampleRate, next.isMPEG1 == header.isMPEG1 {
                return (offset, header)
            }
            offset += 1
        }
        return nil
    }

    /// Walks frames from `from` to the end of `bytes`. Returns nil if a frame disagrees with `layout`'s bitrate or
    /// sample rate, or the sync is lost before the last whole frame: then the bytes can't be timed by the formula.
    public func checkedFrames(in bytes: [UInt8], from: Int) -> Int? {
        var offset = from
        var count = 0
        while offset + 4 <= bytes.count {
            guard let frame = Self.header(in: bytes, at: offset) else {
                return bytes.count - offset < header.length + 4 && count > 0 ? count : nil
            }
            guard frame.agrees(with: header) else { return nil }
            count += 1
            offset += frame.length
        }
        return count
    }

    public static func header(in bytes: [UInt8], at offset: Int) -> FrameHeader? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        let b1 = bytes[offset + 1], b2 = bytes[offset + 2], b3 = bytes[offset + 3]
        guard bytes[offset] == 0xFF, b1 & 0xE0 == 0xE0 else { return nil }
        let version = (b1 >> 3) & 0x03 // 3 = MPEG1, 2 = MPEG2, 0 = MPEG2.5, 1 reserved
        let layer = (b1 >> 1) & 0x03 // 1 = layer III
        guard version != 1, layer == 1 else { return nil }
        let bitrateIndex = Int(b2 >> 4)
        let sampleRateIndex = Int((b2 >> 2) & 0x03)
        guard bitrateIndex > 0, bitrateIndex < 15, sampleRateIndex < 3 else { return nil }
        let isMPEG1 = version == 3
        let bitrates = isMPEG1
            ? [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
            : [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
        let rates = [44_100, 48_000, 32_000]
        let sampleRate = rates[sampleRateIndex] >> (isMPEG1 ? 0 : (version == 2 ? 1 : 2))
        let bitrate = bitrates[bitrateIndex] * 1_000
        let padding = Int((b2 >> 1) & 0x01)
        let length = (isMPEG1 ? 144 : 72) * bitrate / sampleRate + padding
        guard length > 4 else { return nil }
        return FrameHeader(
            bitrate: bitrate,
            sampleRate: sampleRate,
            samplesPerFrame: isMPEG1 ? 1_152 : 576,
            length: length,
            isMPEG1: isMPEG1,
            isMono: (b3 >> 6) == 3
        )
    }

    private static func ascii(_ bytes: [UInt8], at offset: Int, count: Int) -> String {
        guard offset >= 0, offset + count <= bytes.count else { return "" }
        return String(decoding: bytes[offset..<offset + count], as: UTF8.self)
    }
}
