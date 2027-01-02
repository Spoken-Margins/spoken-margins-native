import Foundation

/// One friend's Margin to find in the listener's copy: where the sender's clip sat, and its fingerprint (#6017).
public struct LandmarkPlacementRequest: Equatable, Sendable {
    public let marginId: String
    /// The Margin's time in the sender's copy.
    public let senderMediaTimeMs: Int
    public let clipStartMs: Int
    public let clipEndMs: Int
    public let hashes: [LandmarkFingerprint.Hash]
    /// The clip of the seconds after the Margin, when the sender's copy had them. It must line up with the same shift.
    public let after: AfterClip?

    public struct AfterClip: Equatable, Sendable {
        public let clipStartMs: Int
        public let clipEndMs: Int
        public let hashes: [LandmarkFingerprint.Hash]

        public init(clipStartMs: Int, clipEndMs: Int, hashes: [LandmarkFingerprint.Hash]) {
            self.clipStartMs = clipStartMs
            self.clipEndMs = clipEndMs
            self.hashes = hashes
        }
    }

    public init(
        marginId: String, senderMediaTimeMs: Int, clipStartMs: Int, clipEndMs: Int, hashes: [LandmarkFingerprint.Hash],
        after: AfterClip? = nil
    ) {
        self.after = after
        self.marginId = marginId
        self.senderMediaTimeMs = senderMediaTimeMs
        self.clipStartMs = clipStartMs
        self.clipEndMs = clipEndMs
        self.hashes = hashes
    }
}

public enum LandmarkPlacementOutcome: Equatable, Sendable {
    /// Found: the Margin's time in the listener's copy.
    case placed(listenerMediaTimeMs: Int, votes: Int, rivalVotes: Int)
    /// Not found or not tried: the Margin keeps the sender's time and the approximate wording.
    case notPlaced(reason: String)

    public var listenerMediaTimeMs: Int? {
        if case .placed(let ms, _, _) = self { return ms }
        return nil
    }
}

public struct LandmarkPlacementReport: Equatable, Sendable {
    public var outcomes: [String: LandmarkPlacementOutcome]
    public var bytesFetched: Int
    /// Why the scan didn't run, or stopped early; nil when every window of every unplaced Margin has been searched.
    public var stopReason: String?
    /// What this copy is known to hold after this scan, for the next one.
    public var progress: LandmarkPlacementProgress
}

/// What earlier scans of one copy found and searched, so the next scan of the same copy goes on from there without
/// reading those bytes again. It holds only for that copy (the same address and length), and is kept in memory.
public struct LandmarkPlacementProgress: Equatable, Sendable {
    struct Found: Equatable, Sendable {
        let listenerMediaTimeMs: Int
        let votes: Int
        let rivalVotes: Int
        let shiftSeconds: Double
    }

    var layout: MP3StreamLayout?
    var found: [String: Found] = [:]
    /// Each Margin's byte ranges already searched.
    var searched: [String: [Range<Int>]] = [:]
    var missReason: [String: String] = [:]

    public init() {}

    /// Each placed Margin's time in the listener's copy.
    public var placements: [String: Int] { found.mapValues(\.listenerMediaTimeMs) }
}

/// Places a friend's podcast Margins, first to last, against small byte ranges of the exact copy the listener plays,
/// without downloading the episode (#6017). The web mirror is `Web/src/shared/landmark/placer.ts`.
///
/// Rules (both sides):
/// - Only a constant-bitrate MP3 is scanned, checked by `probeCount` spot reads across the file and by every frame of
///   every range fetched; anything else leaves every Margin at the sender's time.
/// - Each Margin is looked for within ± each of `windowsSeconds`, around where the offset of the nearest placed Margin
///   puts it.
/// - A placement needs `LandmarkFingerprint.Match.isConfident`, and when the packet has the seconds after the Margin
///   too, that clip must line up with the same shift (within `agreementSeconds`). Equal lengths are never evidence.
/// - A scan fetches at most `byteBudget`, shared so that a Margin that can't be found doesn't use up the others' search
///   (`place`, docs/landmark-fingerprint.md).
public struct LandmarkStreamPlacer: Sendable {
    public typealias Fetch = @Sendable (_ range: Range<Int>) async throws -> [UInt8]
    public typealias Decode = @Sendable (_ mp3Bytes: [UInt8]) async throws -> [Float]

    public static let defaultByteBudget = 24 * 1_024 * 1_024
    public static let prefixBytes = 65_536
    public static let probeCount = 6
    public static let probeBytes = 4_096
    public static let windowsSeconds: [Double] = [20, 90, 240]
    public static let agreementSeconds = 0.25
    /// After this many Margins missed in a row, the shift has probably moved past the middle window, so the widest one
    /// is read without waiting.
    static let missesBeforeWidest = 3
    static let guardSeconds = 1.0

    public let totalBytes: Int
    public let byteBudget: Int
    public let fetch: Fetch
    public let decode: Decode

    public init(totalBytes: Int, byteBudget: Int = Self.defaultByteBudget, fetch: @escaping Fetch, decode: @escaping Decode) {
        self.totalBytes = totalBytes
        self.byteBudget = byteBudget
        self.fetch = fetch
        self.decode = decode
    }

    /// Places the Margins, first to last. `onPlaced` hears each Margin placed by this scan as soon as it is found, so the
    /// listener can reach it at its place before the whole scan ends; those `progress` already placed are not repeated.
    ///
    /// The budget is shared in two passes:
    /// 1. Each Margin, first to last, gets the narrow window and, on a miss, the middle one. The widest follows at once
    ///    for a Margin right after a placed one, with room left for the narrow search of every Margin not searched yet;
    ///    and for one with none placed before it, or the latest of `missesBeforeWidest` misses in a row, with that room
    ///    counted up to half the budget.
    /// 2. What is left goes to the windows held back, every narrower one before any wider one.
    public func place(
        _ requests: [LandmarkPlacementRequest],
        progress: LandmarkPlacementProgress = LandmarkPlacementProgress(),
        onPlaced: (@Sendable (_ marginId: String, _ listenerMediaTimeMs: Int) async -> Void)? = nil
    ) async -> LandmarkPlacementReport {
        var report = LandmarkPlacementReport(outcomes: [:], bytesFetched: 0, stopReason: nil, progress: progress)
        let ordered = requests.sorted { ($0.senderMediaTimeMs, $0.marginId) < ($1.senderMediaTimeMs, $1.marginId) }
        for request in ordered {
            if let found = progress.found[request.marginId] {
                report.outcomes[request.marginId] = .placed(
                    listenerMediaTimeMs: found.listenerMediaTimeMs, votes: found.votes, rivalVotes: found.rivalVotes)
            } else if Double(request.clipEndMs - request.clipStartMs) < Double(LandmarkFingerprint.minimumClipDurationMs)
                        || request.hashes.isEmpty {
                report.outcomes[request.marginId] = .notPlaced(reason: "clip_too_short")
            }
        }
        func stop(_ reason: String) -> LandmarkPlacementReport {
            for request in ordered where report.outcomes[request.marginId] == nil {
                report.outcomes[request.marginId] = .notPlaced(reason: reason)
            }
            report.stopReason = reason
            return report
        }
        let open = ordered.indices.filter { report.outcomes[ordered[$0].marginId] == nil }
        guard !open.isEmpty else { return report }

        if report.progress.layout == nil {
            guard totalBytes > Self.prefixBytes else { return stop("episode_too_small") }

            // Layout from the first bytes.
            var layout: MP3StreamLayout?
            var prefixLength = Self.prefixBytes
            for _ in 0..<2 {
                guard let prefix = await read(0..<min(totalBytes, prefixLength), into: &report) else {
                    return stop(report.stopReason ?? "fetch_failed")
                }
                switch MP3StreamLayout.parse(prefix: prefix) {
                case .layout(let parsed): layout = parsed
                case .needsPrefix(let length): prefixLength = length
                case .unsupported(let reason): return stop(reason)
                }
                if layout != nil { break }
            }
            guard let layout else { return stop("id3_tag_too_large") }

            // Spot checks that the bitrate holds across the file.
            for probe in 1...Self.probeCount {
                let at = layout.audioStart + (totalBytes - layout.audioStart) * probe / (Self.probeCount + 1)
                guard let bytes = await read(at..<min(totalBytes, at + Self.probeBytes), into: &report) else {
                    return stop(report.stopReason ?? "fetch_failed")
                }
                guard let first = MP3StreamLayout.firstFrame(in: bytes, from: 0),
                      layout.checkedFrames(in: bytes, from: first.offset) != nil else {
                    return stop("bitrate_not_constant")
                }
            }
            report.progress.layout = layout
        }
        guard let layout = report.progress.layout else { return stop("id3_tag_too_large") }

        // Pass 1.
        let widest = Self.windowsSeconds.count - 1
        var missesInARow = 0
        var triedWidest = false
        for index in ordered.indices {
            let id = ordered[index].marginId
            var read = false
            for level in 0..<widest where report.outcomes[id] == nil {
                guard let range = unsearched(index, level, ordered, layout, report.progress),
                      report.bytesFetched + range.count <= byteBudget else { continue }
                if let reason = await search(range, ordered[index], layout, &report, onPlaced: onPlaced) { return stop(reason) }
                read = true
            }
            // The widest window, at once: after a placed Margin (an advert probably came between them), or while no
            // earlier one is placed (the listener's shift is not known yet).
            let afterPlaced = index > 0 && report.progress.found[ordered[index - 1].marginId] != nil
            let shiftUnknown = !ordered[..<index].contains { report.progress.found[$0.marginId] != nil }
            if report.outcomes[id] == nil, afterPlaced || shiftUnknown,
               let range = unsearched(index, widest, ordered, layout, report.progress) {
                let narrow = laterNarrow(index, ordered, layout, report)
                if report.bytesFetched + range.count + (afterPlaced ? narrow : min(narrow, byteBudget / 2)) <= byteBudget {
                    if let reason = await search(range, ordered[index], layout, &report, onPlaced: onPlaced) { return stop(reason) }
                    read = true
                }
            }
            if report.progress.found[id] != nil {
                missesInARow = 0
                triedWidest = false
                continue
            }
            if read { missesInARow += 1 }
            if read, !triedWidest, missesInARow >= Self.missesBeforeWidest,
               let range = unsearched(index, widest, ordered, layout, report.progress),
               report.bytesFetched + range.count + min(laterNarrow(index, ordered, layout, report), byteBudget / 2) <= byteBudget {
                triedWidest = true
                if let reason = await search(range, ordered[index], layout, &report, onPlaced: onPlaced) { return stop(reason) }
            }
        }

        // Pass 2: a Margin placed here moves the later ones' windows, so the choice is made afresh each time.
        while true {
            var next: (level: Int, index: Int, range: Range<Int>)?
            for index in open where report.outcomes[ordered[index].marginId] == nil {
                for level in 0..<(next?.level ?? Self.windowsSeconds.count) {
                    guard let range = unsearched(index, level, ordered, layout, report.progress),
                          report.bytesFetched + range.count <= byteBudget else { continue }
                    next = (level, index, range)
                    break
                }
            }
            guard let next else { break }
            if let reason = await search(next.range, ordered[next.index], layout, &report, onPlaced: onPlaced) { return stop(reason) }
        }

        for index in open where report.outcomes[ordered[index].marginId] == nil {
            let id = ordered[index].marginId
            let held = Self.windowsSeconds.indices.contains { unsearched(index, $0, ordered, layout, report.progress) != nil }
            if held { report.stopReason = "byte_budget" }
            report.outcomes[id] = .notPlaced(reason: held ? "byte_budget" : report.progress.missReason[id] ?? "not_found")
        }
        return report
    }

    /// The bytes of one window of one Margin, around where the nearest placed Margin's offset puts it (the one before
    /// it, else the one after); nil when the window holds no audio.
    private func range(
        _ index: Int, _ level: Int, _ ordered: [LandmarkPlacementRequest], _ layout: MP3StreamLayout,
        _ progress: LandmarkPlacementProgress
    ) -> Range<Int>? {
        let request = ordered[index]
        let nearest = ordered[..<index].last { progress.found[$0.marginId] != nil }
            ?? ordered[(index + 1)...].first { progress.found[$0.marginId] != nil }
        let shift = nearest.flatMap { progress.found[$0.marginId]?.shiftSeconds } ?? 0
        let window = Self.windowsSeconds[level]
        let expected = Double(request.clipStartMs) / 1_000 + shift
        let clipSeconds = Double(request.clipEndMs - request.clipStartMs) / 1_000
        let afterEnd = request.after.map { Double($0.clipEndMs - request.clipStartMs) / 1_000 } ?? clipSeconds
        let from = max(layout.audioStart, layout.byte(atSeconds: expected - window - Self.guardSeconds))
        let to = min(totalBytes, layout.byte(atSeconds: expected + max(clipSeconds, afterEnd) + window + Self.guardSeconds))
        return to - from > layout.header.length * 4 ? from..<to : nil
    }

    /// The bytes the narrow window of every later Margin not searched yet would take.
    private func laterNarrow(
        _ index: Int, _ ordered: [LandmarkPlacementRequest], _ layout: MP3StreamLayout, _ report: LandmarkPlacementReport
    ) -> Int {
        ordered.indices.filter { later in
            later > index && report.outcomes[ordered[later].marginId] == nil
                && report.progress.searched[ordered[later].marginId] == nil
        }.reduce(0) { $0 + (range($1, 0, ordered, layout, report.progress)?.count ?? 0) }
    }

    /// `range`, unless the Margin was already searched across all of it. The guard seconds at each end don't count: a
    /// shift that moved by less would read the same bytes again.
    private func unsearched(
        _ index: Int, _ level: Int, _ ordered: [LandmarkPlacementRequest], _ layout: MP3StreamLayout,
        _ progress: LandmarkPlacementProgress
    ) -> Range<Int>? {
        guard let range = range(index, level, ordered, layout, progress) else { return nil }
        let done = progress.searched[ordered[index].marginId] ?? []
        let guardBytes = layout.byte(atSeconds: Self.guardSeconds) - layout.byte(atSeconds: 0)
        return done.contains { $0.lowerBound <= range.lowerBound + guardBytes && range.upperBound - guardBytes <= $0.upperBound }
            ? nil : range
    }

    /// Reads one range and looks for one Margin in it. Returns why the whole scan must stop, or nil to go on.
    private func search(
        _ range: Range<Int>, _ request: LandmarkPlacementRequest, _ layout: MP3StreamLayout,
        _ report: inout LandmarkPlacementReport,
        onPlaced: (@Sendable (_ marginId: String, _ listenerMediaTimeMs: Int) async -> Void)?
    ) async -> String? {
        let id = request.marginId
        guard let bytes = await read(range, into: &report) else { return report.stopReason ?? "fetch_failed" }
        guard let first = MP3StreamLayout.firstFrame(in: bytes, from: 0) else {
            report.progress.searched[id, default: []].append(range)
            return nil
        }
        guard layout.checkedFrames(in: bytes, from: first.offset) != nil else { return "bitrate_not_constant" }
        let sliceStart = layout.seconds(atByte: range.lowerBound + first.offset)
        guard let samples = try? await decode(Array(bytes[first.offset...])), !samples.isEmpty else { return "decode_failed" }
        let searched = LandmarkFingerprint.Index(samples: samples)
        report.progress.searched[id, default: []].append(range)
        guard let match = LandmarkFingerprint.match(clip: request.hashes, in: searched), match.isConfident else { return nil }
        let clipStart = Double(request.clipStartMs) / 1_000
        let clipSeconds = Double(request.clipEndMs - request.clipStartMs) / 1_000
        let listenerClipStart = sliceStart + match.seconds
        if let after = request.after {
            // The same moment must be found from both sides: a clip that is an ad in the sender's copy can match
            // the same ad elsewhere in the listener's, but the episode after it won't agree.
            let afterMatch = LandmarkFingerprint.match(clip: after.hashes, in: searched)
            let afterShift = afterMatch.map { sliceStart + $0.seconds - Double(after.clipStartMs) / 1_000 }
            guard let afterMatch, afterMatch.isConfident, let afterShift,
                  abs(afterShift - (listenerClipStart - clipStart)) <= Self.agreementSeconds else {
                // A wider window may hold the after clip, or the right place for both; if none agrees, it
                // stays unplaced.
                report.progress.missReason[id] = "clips_disagree"
                return nil
            }
        }
        let listenerMs = max(0, Int(((listenerClipStart + clipSeconds) * 1_000).rounded())
            + (request.senderMediaTimeMs - request.clipEndMs))
        report.progress.found[id] = .init(
            listenerMediaTimeMs: listenerMs, votes: match.votes, rivalVotes: match.rivalVotes,
            shiftSeconds: listenerClipStart - clipStart)
        report.outcomes[id] = .placed(listenerMediaTimeMs: listenerMs, votes: match.votes, rivalVotes: match.rivalVotes)
        await onPlaced?(id, listenerMs)
        return nil
    }

    private func read(_ range: Range<Int>, into report: inout LandmarkPlacementReport) async -> [UInt8]? {
        do {
            let bytes = try await fetch(range)
            report.bytesFetched += bytes.count
            return bytes
        } catch {
            report.stopReason = "fetch_failed"
            return nil
        }
    }
}

/// Turns heard audio at any rate into the fingerprint's 8 kHz mono, with a windowed-sinc low-pass at 3.6 kHz.
public enum LandmarkResampler {
    public static func resample(_ samples: [Float], from sampleRate: Double) -> [Float] {
        let target = Double(LandmarkFingerprint.sampleRate)
        guard sampleRate > 0, !samples.isEmpty else { return [] }
        if abs(sampleRate - target) < 0.5 { return samples }
        let ratio = sampleRate / target
        let cutoff = 3_600 / sampleRate // cycles per input sample
        let halfWidth = Int((16 * max(1, ratio)).rounded(.up))
        let outputCount = Int(Double(samples.count) / ratio)
        var output = [Float](repeating: 0, count: outputCount)
        for n in 0..<outputCount {
            let center = Double(n) * ratio
            let lo = max(0, Int(center.rounded(.down)) - halfWidth)
            let hi = min(samples.count - 1, Int(center.rounded(.down)) + halfWidth)
            var sum = 0.0
            var weight = 0.0
            if lo <= hi {
                for m in lo...hi {
                    let d = Double(m) - center
                    let x = 2 * cutoff * d
                    let sinc = abs(x) < 1e-9 ? 1 : sin(Double.pi * x) / (Double.pi * x)
                    let w = abs(d) >= Double(halfWidth) ? 0 : 0.42 + 0.5 * cos(Double.pi * d / Double(halfWidth))
                        + 0.08 * cos(2 * Double.pi * d / Double(halfWidth))
                    let h = sinc * w
                    sum += Double(samples[m]) * h
                    weight += h
                }
            }
            output[n] = weight > 0 ? Float(sum / weight) : 0
        }
        return output
    }
}

/// Records the landmark clips of the listener's own podcast Margin (#6017): the 8 seconds before it and the 8 after,
/// from two small byte ranges of the exact copy they heard. The web mirror is `Web/src/app/logic/landmark-record.ts`.
public enum LandmarkClipRecorder {
    /// The most bytes one Margin's recording may read.
    public static let byteBudget = 2 * 1_024 * 1_024
    static let guardSeconds = 1.0

    /// The clips of a Margin at `atMs` in the copy `fetch` reads, or nil when the copy can't give them: too near the
    /// start, not a constant-bitrate MP3, a fetch or decode that fails, or more than the budget.
    public static func record(
        atMs: Int, totalBytes: Int,
        fetch: @escaping LandmarkStreamPlacer.Fetch, decode: @escaping LandmarkStreamPlacer.Decode,
        byteBudget: Int = Self.byteBudget
    ) async -> LandmarkClipPair? {
        let rate = LandmarkFingerprint.sampleRate
        let at = Double(atMs) / 1_000
        let clipSeconds = Double(LandmarkFingerprint.clipDurationMs) / 1_000
        let minimumSamples = LandmarkFingerprint.minimumClipDurationMs * rate / 1_000
        guard atMs >= LandmarkFingerprint.minimumClipDurationMs, totalBytes > LandmarkStreamPlacer.prefixBytes else { return nil }
        var spent = 0
        func read(_ range: Range<Int>) async throws -> [UInt8] {
            spent += range.count
            guard spent <= byteBudget else { throw CancellationError() }
            return try await fetch(range)
        }
        do {
            var layout: MP3StreamLayout?
            var prefixLength = LandmarkStreamPlacer.prefixBytes
            for _ in 0..<2 where layout == nil {
                switch MP3StreamLayout.parse(prefix: try await read(0..<min(totalBytes, prefixLength))) {
                case .layout(let parsed): layout = parsed
                case .needsPrefix(let length): prefixLength = length
                case .unsupported: return nil
                }
            }
            guard let layout else { return nil }
            let from = max(layout.audioStart, layout.byte(atSeconds: at - clipSeconds - guardSeconds))
            let to = min(totalBytes, layout.byte(atSeconds: at + clipSeconds + guardSeconds))
            guard to > from else { return nil }
            let bytes = try await read(from..<to)
            guard let first = MP3StreamLayout.firstFrame(in: bytes, from: 0),
                  layout.checkedFrames(in: bytes, from: first.offset) != nil else { return nil }
            let sliceStart = layout.seconds(atByte: from + first.offset)
            let samples = try await decode(Array(bytes[first.offset...]))
            func index(_ seconds: Double) -> Int {
                max(0, min(samples.count, Int(((seconds - sliceStart) * Double(rate)).rounded())))
            }
            let endIndex = index(at)
            let startIndex = index(max(0, at - clipSeconds, sliceStart))
            guard endIndex - startIndex >= minimumSamples,
                  let clip = LandmarkClip.make(
                    samples: Array(samples[startIndex..<endIndex]),
                    startMs: Int(((sliceStart + Double(startIndex) / Double(rate)) * 1_000).rounded())
                  ) else { return nil }
            let afterEnd = min(samples.count, endIndex + LandmarkFingerprint.clipDurationMs * rate / 1_000)
            let after = afterEnd - endIndex >= minimumSamples
                ? LandmarkClip.make(
                    samples: Array(samples[endIndex..<afterEnd]),
                    startMs: Int(((sliceStart + Double(endIndex) / Double(rate)) * 1_000).rounded()))
                : nil
            return LandmarkClipPair(clip: clip, after: after)
        } catch {
            return nil
        }
    }
}

/// Whether a podcast session pins its streamed copy for landmark clips and placement (#6017).
public enum StreamedCopyPinRule {
    /// A session with no downloaded file streams, so it pins. One with a downloaded file pins only when it is known to
    /// stream the publisher's address all the same: "Play now" streams while the download runs, and a download that
    /// finishes a few seconds in doesn't change the copy the listener hears, so the Margins they save there still need
    /// clips from that copy. When nobody can say what the session plays, a downloaded file keeps today's file path.
    public static func pins(hasDownloadedFile: Bool, sessionStreamsOriginal: Bool) -> Bool {
        !hasDownloadedFile || sessionStreamsOriginal
    }
}
