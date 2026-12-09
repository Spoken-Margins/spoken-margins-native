import Foundation
import SessionKit
#if canImport(AVFoundation)
import AVFoundation
#endif

/// Decodes a slice of an MP3 episode (starting at a frame) to the landmark fingerprint's 8 kHz mono (#6017), for the
/// stream placer and the clip recorder. The web does the same with the browser's decoder.
public enum LandmarkAudioDecoder {
    public enum Failure: Error { case unavailable, unreadable }

    public static func decode8k(_ mp3: [UInt8]) throws -> [Float] {
        #if canImport(AVFoundation)
        let url = FileManager.default.temporaryDirectory
            .appending(path: "landmark-\(UUID().uuidString).mp3", directoryHint: .notDirectory)
        try Data(mp3).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let file = try AVAudioFile(forReading: url)
        let input = file.processingFormat
        guard file.length > 0,
              let source = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw Failure.unreadable
        }
        try file.read(into: source)
        guard let output = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: Double(LandmarkFingerprint.sampleRate), channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: output) else { throw Failure.unreadable }
        let capacity = AVAudioFrameCount((Double(source.frameLength) * output.sampleRate / input.sampleRate).rounded(.up)) + 1_024
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { throw Failure.unreadable }
        var fed = false
        var conversionError: NSError?
        let status = converter.convert(to: converted, error: &conversionError) { _, outStatus in
            if fed {
                outStatus.pointee = .endOfStream
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return source
        }
        if status == .error { throw conversionError ?? Failure.unreadable }
        guard let channel = converted.floatChannelData?[0] else { throw Failure.unreadable }
        return Array(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
        #else
        _ = mp3
        throw Failure.unavailable
        #endif
    }
}
