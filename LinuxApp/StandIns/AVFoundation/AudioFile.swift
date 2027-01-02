// Plain PCM in WAV and CAF files, read and written for real. A compressed file (AAC, MP3) needs Apple's decoders, and says so.
import AppleOnly
import Foundation
open class AVAudioFile: NSObject, @unchecked Sendable {
    public let url: URL, fileFormat: AVAudioFormat, processingFormat: AVAudioFormat
    public private(set) var length: AVAudioFramePosition = 0
    public var framePosition: AVAudioFramePosition = 0
    private let bits: Int, isFloat: Bool, bigEndian: Bool, caf: Bool, start: Int
    private var handle: FileHandle?
    private let lock = NSLock()
    private var frameBytes: Int { bits / 8 * Int(fileFormat.channelCount) }

    public convenience init(forReading u: URL) throws { try self.init(forReading: u, commonFormat: .pcmFormatFloat32, interleaved: false) }
    public init(forReading u: URL, commonFormat: AVAudioCommonFormat, interleaved: Bool) throws {
        let h = try FileHandle(forReadingFrom: u), size = Int(try h.seekToEnd()); try h.seek(toOffset: 0)
        let head = try h.read(upToCount: 65536) ?? Data(), d = [UInt8](head)
        func le(_ i: Int, _ n: Int) -> Int { (0..<n).reduce(0) { $0 | Int(d[i + $1]) << (8 * $1) } }
        func be(_ i: Int, _ n: Int) -> Int { (0..<n).reduce(0) { $0 << 8 | Int(d[i + $1]) } }
        func tag(_ i: Int) -> String { String(decoding: d[i..<i + 4], as: UTF8.self) }
        var rate = 0.0, channels = 0, bits = 0, float = false, big = false, from = -1, bytes = 0, caf = false
        if d.count > 12, tag(0) == "RIFF", tag(8) == "WAVE" {
            var i = 12
            while i + 8 <= d.count { let n = le(i + 4, 4)
                if tag(i) == "fmt ", i + 24 <= d.count { let kind = le(i + 8, 2); channels = le(i + 10, 2); rate = Double(le(i + 12, 4)); bits = le(i + 22, 2); float = kind == 3 || (kind == 0xFFFE && i + 34 <= d.count && le(i + 32, 2) == 3) }
                if tag(i) == "data" { from = i + 8; bytes = min(n, size - from); break }
                i += 8 + n + n % 2 }
        } else if d.count > 8, tag(0) == "caff" { caf = true
            var i = 8
            while i + 12 <= d.count { let n = be(i + 4, 8)
                if tag(i) == "desc", i + 44 <= d.count, tag(i + 20) == "lpcm" { rate = Double(bitPattern: UInt64(bitPattern: Int64(be(i + 12, 8)))); let flags = be(i + 24, 4); float = flags & 1 != 0; big = flags & 2 == 0; channels = be(i + 36, 4); bits = be(i + 40, 4) }
                if tag(i) == "data" { from = i + 16; bytes = n < 0 ? size - from : min(n - 4, size - from); break }
                i += 12 + n }
        }
        guard from >= 0, rate > 0, channels > 0, [16, 24, 32].contains(bits), let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels)),
              let wanted = AVAudioFormat(commonFormat: commonFormat, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: interleaved) else {
            // A file with no audio in it is refused here as on a phone. Only a real compressed file needs Apple.
            let compressed = d.count > 12 && (tag(4) == "ftyp" || tag(0).hasPrefix("ID3") || tag(0) == "OggS" || (d[0] == 0xFF && d[1] & 0xE0 == 0xE0) || from >= 0)
            if compressed { AppleOnly.touch("decoding compressed audio") }
            throw NSError(domain: "com.apple.coreaudio.avfaudio", code: 1_954_115_647)
        }
        url = u; fileFormat = format; processingFormat = wanted; self.bits = bits; isFloat = float; bigEndian = big; self.caf = caf; start = from; handle = h
        super.init(); length = AVAudioFramePosition(bytes / frameBytes)
    }
    public convenience init(forWriting u: URL, settings: [String: Any]) throws { try self.init(forWriting: u, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false) }
    public init(forWriting u: URL, settings: [String: Any], commonFormat: AVAudioCommonFormat, interleaved: Bool) throws {
        func int(_ k: String) -> Int? { (settings[k] as? NSNumber)?.intValue ?? settings[k] as? Int ?? (settings[k] as? UInt32).map(Int.init) ?? (settings[k] as? AVAudioChannelCount).map(Int.init) }
        let rate = (settings[AVSampleRateKey] as? NSNumber)?.doubleValue ?? settings[AVSampleRateKey] as? Double ?? 44100, channels = int(AVNumberOfChannelsKey) ?? 1
        let kind = u.pathExtension.lowercased()
        guard (int(AVFormatIDKey) ?? Int(kAudioFormatLinearPCM)) == Int(kAudioFormatLinearPCM), ["wav", "wave", "caf"].contains(kind),
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels)), let process = AVAudioFormat(commonFormat: commonFormat, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: interleaved) else { AppleOnly.touch("encoding compressed audio"); throw CocoaError(.featureUnsupported) }
        isFloat = settings[AVLinearPCMIsFloatKey] as? Bool ?? false; bits = isFloat ? 32 : 16; bigEndian = false; caf = kind == "caf"; start = caf ? 68 : 44
        guard FileManager.default.createFile(atPath: u.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        url = u; fileFormat = format; processingFormat = process; handle = try FileHandle(forUpdating: u)
        super.init(); try header()
    }
    private func header() throws {
        let data = Int(length) * frameBytes; var h: [UInt8] = []
        func le(_ v: Int, _ n: Int) { for i in 0..<n { h.append(UInt8(truncatingIfNeeded: v >> (8 * i))) } }
        func be(_ v: UInt64, _ n: Int) { for i in (0..<n).reversed() { h.append(UInt8(truncatingIfNeeded: v >> UInt64(8 * i))) } }
        let channels = Int(fileFormat.channelCount), rate = fileFormat.sampleRate
        if caf { h += Array("caff".utf8); be(1, 2); be(0, 2); h += Array("desc".utf8); be(32, 8); be(rate.bitPattern, 8); h += Array("lpcm".utf8); be(isFloat ? 3 : 2, 4); be(UInt64(frameBytes), 4); be(1, 4); be(UInt64(channels), 4); be(UInt64(bits), 4); h += Array("data".utf8); be(UInt64(data + 4), 8); be(0, 4) }
        else { h += Array("RIFF".utf8); le(36 + data, 4); h += Array("WAVEfmt ".utf8); le(16, 4); le(isFloat ? 3 : 1, 2); le(channels, 2); le(Int(rate), 4); le(Int(rate) * frameBytes, 4); le(frameBytes, 2); le(bits, 2); h += Array("data".utf8); le(data, 4) }
        try handle?.seek(toOffset: 0); try handle?.write(contentsOf: Data(h))
    }
    public func write(from b: AVAudioPCMBuffer) throws { lock.lock(); defer { lock.unlock() }
        guard let handle else { throw CocoaError(.fileWriteUnknown) }
        let channels = Int(fileFormat.channelCount), n = Int(b.frameLength); var out = Data(capacity: n * frameBytes)
        for i in 0..<n { for c in 0..<channels {
            let v: Float = b.sample(frame: i, channel: c)
            if isFloat { withUnsafeBytes(of: v) { out.append(contentsOf: $0) } } else { withUnsafeBytes(of: Int16(max(-32768, min(32767, (v * 32768).rounded())))) { out.append(contentsOf: $0) } }
        } }
        try handle.seek(toOffset: UInt64(start + Int(length) * frameBytes)); try handle.write(contentsOf: out); length += AVAudioFramePosition(n); framePosition = length; try header()
    }
    public func read(into b: AVAudioPCMBuffer) throws { try read(into: b, frameCount: b.frameCapacity) }
    public func read(into b: AVAudioPCMBuffer, frameCount: AVAudioFrameCount) throws { lock.lock(); defer { lock.unlock() }
        guard let handle else { throw CocoaError(.fileReadUnknown) }
        let n = Int(min(AVAudioFramePosition(min(frameCount, b.frameCapacity)), max(0, length - framePosition))), channels = Int(fileFormat.channelCount), width = bits / 8
        try handle.seek(toOffset: UInt64(start + Int(framePosition) * frameBytes))
        let d = [UInt8](try handle.read(upToCount: n * frameBytes) ?? Data())
        for i in 0..<(d.count / frameBytes) { for c in 0..<channels {
            let at = i * frameBytes + c * width; var raw: UInt32 = 0
            for k in 0..<width { raw |= UInt32(d[bigEndian ? at + width - 1 - k : at + k]) << UInt32(8 * k) }
            let v: Float = isFloat ? Float(bitPattern: raw) : Float(Int32(bitPattern: raw << UInt32(32 - bits))) / 2_147_483_648
            b.set(v, frame: i, channel: c)
        } }
        b.frameLength = AVAudioFrameCount(d.count / frameBytes); framePosition += AVAudioFramePosition(b.frameLength)
    }
    public func close() { try? handle?.close(); handle = nil }
}
