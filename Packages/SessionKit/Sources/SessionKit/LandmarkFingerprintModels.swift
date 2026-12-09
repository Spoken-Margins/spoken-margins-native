import Foundation

/// The open fingerprint of the seconds before one Margin, as the sender heard them (#6017).
public struct LandmarkClip: Codable, Equatable, Sendable {
    /// The clip's start and end in the sender's copy. The end is normally the Margin's own time.
    public let clipStartMs: Int
    public let clipEndMs: Int
    /// `LandmarkFingerprint.encode` of the clip's hashes.
    public let hashes: String

    public init(clipStartMs: Int, clipEndMs: Int, hashes: String) {
        self.clipStartMs = clipStartMs
        self.clipEndMs = clipEndMs
        self.hashes = hashes
    }

    /// The clip of `samples` (8 kHz mono) that starts at `startMs`, or nil when it's too short or holds no hashes.
    public static func make(samples: [Float], startMs: Int) -> LandmarkClip? {
        let durationMs = samples.count * 1_000 / LandmarkFingerprint.sampleRate
        guard durationMs >= LandmarkFingerprint.minimumClipDurationMs else { return nil }
        let hashes = LandmarkFingerprint.hashes(samples: samples)
        guard !hashes.isEmpty else { return nil }
        return LandmarkClip(clipStartMs: startMs, clipEndMs: startMs + durationMs, hashes: LandmarkFingerprint.encode(hashes))
    }

    /// The last `LandmarkFingerprint.clipDurationMs` (at most) of `samples` ending at `endMs`, from audio at any rate
    /// whose first sample plays at `startMs`.
    public static func make(endingAt endMs: Int, samples: [Float], sampleRate: Double, startMs: Int) -> LandmarkClip? {
        let resampled = LandmarkResampler.resample(samples, from: sampleRate)
        let rate = LandmarkFingerprint.sampleRate
        let endIndex = min(resampled.count, max(0, (endMs - startMs) * rate / 1_000))
        let startIndex = max(0, endIndex - LandmarkFingerprint.clipDurationMs * rate / 1_000)
        guard endIndex > startIndex else { return nil }
        return make(samples: Array(resampled[startIndex..<endIndex]), startMs: startMs + startIndex * 1_000 / rate)
    }

    public var decodedHashes: [LandmarkFingerprint.Hash]? { LandmarkFingerprint.decode(hashes) }
}

/// A Margin's before clip and, when the sender's copy had the seconds after it, its after clip (#6017).
public struct LandmarkClipPair: Codable, Equatable, Sendable {
    public let clip: LandmarkClip
    public let after: LandmarkClip?

    public init(clip: LandmarkClip, after: LandmarkClip? = nil) {
        self.clip = clip
        self.after = after
    }
}

/// The optional packet part carrying each Margin's `LandmarkClip` (#6017). It is `required: false` and adds no
/// required capability, so shipped builds skip it and place Margins as they always did.
public struct LandmarkFingerprintArtifact: Codable, Equatable, Sendable {
    public static let schemaVersion = "spoken-margins.landmark-fingerprints.v1"
    public static let path = "artifacts/landmark-fingerprints.json"
    /// Bounds a reader holds a packet to, so a hostile packet can't make the listener's phone do unbounded work.
    public static let maximumMargins = 500
    public static let maximumHashesPerClip = 4_000
    public static let maximumClipDurationMs = 30_000

    public struct Entry: Codable, Equatable, Sendable {
        public let packageScopedId: String
        /// The seconds before the Margin.
        public let clip: LandmarkClip
        /// The seconds after it, when the sender's copy had them.
        public let after: LandmarkClip?

        public init(packageScopedId: String, clip: LandmarkClip, after: LandmarkClip? = nil) {
            self.packageScopedId = packageScopedId
            self.clip = clip
            self.after = after
        }
    }

    public let id: String
    public let schemaVersion: String
    public let algorithm: String
    public let margins: [Entry]

    public init(
        id: String = "landmark-fingerprints",
        schemaVersion: String = LandmarkFingerprintArtifact.schemaVersion,
        algorithm: String = LandmarkFingerprint.algorithm,
        margins: [Entry]
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.algorithm = algorithm
        self.margins = margins
    }

    /// The entries a reader may use: the known algorithm, in bounds, decodable, each Margin once. An entry whose after
    /// clip is out of bounds is dropped whole, so a Margin is never placed on its before clip alone by mistake.
    public func usableEntries() -> [String: Entry] {
        guard algorithm == LandmarkFingerprint.algorithm, margins.count <= Self.maximumMargins else { return [:] }
        var result: [String: Entry] = [:]
        for entry in margins where result[entry.packageScopedId] == nil {
            guard Self.isUsable(entry.clip), entry.after.map(Self.isUsable) ?? true else { continue }
            result[entry.packageScopedId] = entry
        }
        return result
    }

    static func isUsable(_ clip: LandmarkClip) -> Bool {
        let duration = clip.clipEndMs - clip.clipStartMs
        guard clip.clipStartMs >= 0, duration >= LandmarkFingerprint.minimumClipDurationMs,
              duration <= maximumClipDurationMs,
              let hashes = clip.decodedHashes else { return false }
        return !hashes.isEmpty && hashes.count <= maximumHashesPerClip
    }

    /// The placement request for one imported Margin, or nil when its clips can't be read.
    public static func request(marginId: String, senderMediaTimeMs: Int, entry: Entry) -> LandmarkPlacementRequest? {
        guard isUsable(entry.clip), let hashes = entry.clip.decodedHashes else { return nil }
        var after: LandmarkPlacementRequest.AfterClip?
        if let clip = entry.after {
            guard isUsable(clip), let afterHashes = clip.decodedHashes else { return nil }
            after = .init(clipStartMs: clip.clipStartMs, clipEndMs: clip.clipEndMs, hashes: afterHashes)
        }
        return LandmarkPlacementRequest(
            marginId: marginId, senderMediaTimeMs: senderMediaTimeMs,
            clipStartMs: entry.clip.clipStartMs, clipEndMs: entry.clip.clipEndMs, hashes: hashes, after: after
        )
    }
}
