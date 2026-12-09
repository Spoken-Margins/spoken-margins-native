import Foundation

/// An open, small fingerprint of a few seconds of episode audio, made so a friend's podcast Margin can be found in a
/// listener's copy of the episode whatever ads that copy carries (#6017).
///
/// It is a landmark ("constellation") fingerprint: spectral peaks of 8 kHz mono audio, paired into hashes of
/// (frequency, frequency, time gap). The web (`Web/src/shared/landmark/fingerprint.ts`) computes the same thing, and
/// `Contracts/fixtures/landmark-fingerprint/cases.json` keeps the two in step. The rules are in
/// `docs/landmark-fingerprint.md`; change them only together with `algorithm`.
public enum LandmarkFingerprint {
    public static let algorithm = "sm-landmark-v1"
    public static let sampleRate = 8_000
    public static let frameSize = 1_024
    public static let hopSize = 256
    /// The default clip: the 8 s before a Margin.
    public static let clipDurationMs = 8_000
    /// A clip shorter than this is too little to place on.
    public static let minimumClipDurationMs = 3_000

    static let firstBin = 10
    static let binCount = 390
    static let bandWidth = 65
    static let timeNeighbourhood = 6
    static let frequencyNeighbourhood = 12
    static let peakAboveMean = 0.5
    static let pairLookahead = 39
    static let minimumPairGap = 2
    static let maximumPairGap = 50
    static let pairsPerAnchor = 8
    /// Votes a placement needs, and how far it must lead the best rival offset.
    public static let minimumVotes = 12
    public static let leadOverRival = 2.5

    public struct Hash: Equatable, Hashable, Sendable {
        /// (first peak bin) << 15 | (second peak bin) << 6 | gap in frames.
        public let key: UInt32
        /// Frame index of the first peak, counted from the clip's start.
        public let frame: Int

        public init(key: UInt32, frame: Int) {
            self.key = key
            self.frame = frame
        }
    }

    public struct Peak: Equatable, Sendable {
        public let frame: Int
        public let bin: Int
    }

    /// Seconds per frame step.
    public static var secondsPerFrame: Double { Double(hopSize) / Double(sampleRate) }

    // MARK: - Fingerprint

    public static func hashes(samples: [Float]) -> [Hash] {
        hashes(peaks: peaks(samples: samples))
    }

    public static func peaks(samples: [Float]) -> [Peak] {
        let spectrum = logSpectrogram(samples: samples)
        let frames = spectrum.count
        var result: [Peak] = []
        for t in 0..<frames {
            let row = spectrum[t]
            let mean = row.reduce(0, +) / Double(binCount)
            let lo = max(0, t - timeNeighbourhood)
            let hi = min(frames, t + timeNeighbourhood + 1)
            var band = 0
            while band < binCount {
                var k = band
                for bin in band..<min(binCount, band + bandWidth) where row[bin] > row[k] { k = bin }
                let value = row[k]
                if value > mean + peakAboveMean {
                    let kLo = max(0, k - frequencyNeighbourhood)
                    let kHi = min(binCount, k + frequencyNeighbourhood + 1)
                    var isPeak = true
                    rows: for r in lo..<hi {
                        let other = spectrum[r]
                        for bin in kLo..<kHi where other[bin] > value {
                            isPeak = false
                            break rows
                        }
                    }
                    if isPeak { result.append(Peak(frame: t, bin: k)) }
                }
                band += bandWidth
            }
        }
        return result
    }

    public static func hashes(peaks: [Peak]) -> [Hash] {
        var result: [Hash] = []
        for i in peaks.indices {
            let anchor = peaks[i]
            var paired = 0
            var j = i + 1
            while j < min(peaks.count, i + 1 + pairLookahead) {
                let other = peaks[j]
                let gap = other.frame - anchor.frame
                if gap >= minimumPairGap && gap <= maximumPairGap {
                    let key = UInt32(anchor.bin) << 15 | UInt32(other.bin) << 6 | UInt32(gap)
                    result.append(Hash(key: key, frame: anchor.frame))
                    paired += 1
                    if paired == pairsPerAnchor { break }
                }
                j += 1
            }
        }
        return result
    }

    /// ln(|X| + 1e-6) of bins 10..<400 for each Hann-windowed 1,024-sample frame, 256 samples apart.
    static func logSpectrogram(samples: [Float]) -> [[Double]] {
        let frames = samples.count >= frameSize ? (samples.count - frameSize) / hopSize : 0
        guard frames > 0 else { return [] }
        let fft = RadixTwoFFT.shared
        var rows: [[Double]] = []
        rows.reserveCapacity(frames)
        var real = [Double](repeating: 0, count: frameSize)
        var imaginary = [Double](repeating: 0, count: frameSize)
        for t in 0..<frames {
            let start = t * hopSize
            for n in 0..<frameSize {
                real[n] = Double(samples[start + n]) * fft.window[n]
                imaginary[n] = 0
            }
            fft.transform(&real, &imaginary)
            var row = [Double](repeating: 0, count: binCount)
            for j in 0..<binCount {
                let bin = firstBin + j
                row[j] = Foundation.log((real[bin] * real[bin] + imaginary[bin] * imaginary[bin]).squareRoot() + 1e-6)
            }
            rows.append(row)
        }
        return rows
    }

    // MARK: - Matching

    public struct Match: Equatable, Sendable {
        /// Frame in the searched audio where the clip's first frame lands.
        public let frame: Int
        public let votes: Int
        public let rivalVotes: Int
        public let queryHashes: Int

        public var seconds: Double { Double(frame) * LandmarkFingerprint.secondsPerFrame }
        public var isConfident: Bool {
            votes >= LandmarkFingerprint.minimumVotes
                && Double(votes) >= LandmarkFingerprint.leadOverRival * Double(rivalVotes)
        }
    }

    /// Hash key → frames where it occurs, for audio being searched.
    public struct Index: Sendable {
        let frames: [UInt32: [Int]]

        public init(hashes: [Hash]) {
            var frames: [UInt32: [Int]] = [:]
            for hash in hashes { frames[hash.key, default: []].append(hash.frame) }
            self.frames = frames
        }

        public init(samples: [Float]) {
            self.init(hashes: LandmarkFingerprint.hashes(samples: samples))
        }
    }

    /// Where `clip` best lines up in `index`. Votes are counted in two-frame bins; ties go to the earliest bin.
    public static func match(clip: [Hash], in index: Index) -> Match? {
        var votes: [Int: Int] = [:]
        for hash in clip {
            guard let frames = index.frames[hash.key] else { continue }
            for frame in frames {
                let difference = frame - hash.frame
                let bin = difference >= 0 ? difference / 2 : -((-difference + 1) / 2)
                votes[bin, default: 0] += 1
            }
        }
        guard !votes.isEmpty else { return nil }
        var best = Int.max
        var bestVotes = 0
        for (bin, count) in votes where count > bestVotes || (count == bestVotes && bin < best) {
            best = bin
            bestVotes = count
        }
        var rival = 0
        for (bin, count) in votes where abs(bin - best) > 3 && count > rival { rival = count }
        return Match(frame: best * 2, votes: bestVotes, rivalVotes: rival, queryHashes: clip.count)
    }

    // MARK: - Portable form

    /// Five bytes a hash, big-endian: the 24-bit key, then the 16-bit frame. Base64 in the packet.
    public static func encode(_ hashes: [Hash]) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hashes.count * 5)
        for hash in hashes {
            let frame = UInt16(clamping: max(0, hash.frame))
            bytes.append(UInt8((hash.key >> 16) & 0xFF))
            bytes.append(UInt8((hash.key >> 8) & 0xFF))
            bytes.append(UInt8(hash.key & 0xFF))
            bytes.append(UInt8(frame >> 8))
            bytes.append(UInt8(frame & 0xFF))
        }
        return Data(bytes).base64EncodedString()
    }

    public static func decode(_ base64: String) -> [Hash]? {
        guard let data = Data(base64Encoded: base64), data.count % 5 == 0 else { return nil }
        let bytes = [UInt8](data)
        var result: [Hash] = []
        result.reserveCapacity(bytes.count / 5)
        var i = 0
        while i < bytes.count {
            let key = UInt32(bytes[i]) << 16 | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2])
            let frame = Int(UInt16(bytes[i + 3]) << 8 | UInt16(bytes[i + 4]))
            result.append(Hash(key: key, frame: frame))
            i += 5
        }
        return result
    }
}

/// An in-place iterative radix-2 FFT for 1,024 points, with the Hann window the fingerprint uses (numpy's
/// `hanning`: symmetric, 0.5 − 0.5·cos(2πn/(N−1))).
final class RadixTwoFFT: @unchecked Sendable {
    static let shared = RadixTwoFFT(size: LandmarkFingerprint.frameSize)

    let size: Int
    let window: [Double]
    private let cosines: [Double]
    private let sines: [Double]
    private let reversed: [Int]

    init(size: Int) {
        self.size = size
        window = (0..<size).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size - 1)) }
        cosines = (0..<size / 2).map { cos(-2 * Double.pi * Double($0) / Double(size)) }
        sines = (0..<size / 2).map { sin(-2 * Double.pi * Double($0) / Double(size)) }
        var bits = 0
        while 1 << bits < size { bits += 1 }
        reversed = (0..<size).map { index in
            var value = 0
            for bit in 0..<bits where index & (1 << bit) != 0 { value |= 1 << (bits - 1 - bit) }
            return value
        }
    }

    func transform(_ real: inout [Double], _ imaginary: inout [Double]) {
        for i in 0..<size {
            let j = reversed[i]
            if j > i {
                real.swapAt(i, j)
                imaginary.swapAt(i, j)
            }
        }
        var length = 2
        while length <= size {
            let half = length / 2
            let step = size / length
            var start = 0
            while start < size {
                for k in 0..<half {
                    let wr = cosines[k * step]
                    let wi = sines[k * step]
                    let a = start + k
                    let b = a + half
                    let tr = real[b] * wr - imaginary[b] * wi
                    let ti = real[b] * wi + imaginary[b] * wr
                    real[b] = real[a] - tr
                    imaginary[b] = imaginary[a] - ti
                    real[a] += tr
                    imaginary[a] += ti
                }
                start += length
            }
            length <<= 1
        }
    }
}
