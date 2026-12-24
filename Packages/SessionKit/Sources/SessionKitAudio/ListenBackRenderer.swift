#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation
import SessionKit

/// Renders the week's plan (`ListenBackPlan`, #5630) into one audio file with a chapter per Margin.
///
/// A composition of local clips (the source's lead-ins, the listener's voice, friends' replies) and short system-voice
/// lines, exported once. It is given file URLs and never touches the network: a lead-in with no local copy is the
/// planner's context text, read aloud, or nothing. A line that fails or sticks is skipped and the week still plays; a
/// recording whose file is gone is read from its words, or skipped.
public struct ListenBackRenderer: Sendable {
    /// Where the audio of each Margin is on the phone. Every closure is called off the main thread.
    public struct Sources: Sendable {
        /// The source's local file and the Margin's time in it, for its lead-in; nil when the source isn't on the phone.
        public var leadIn: @Sendable (_ marginId: String) -> (url: URL, marginMs: Int)?
        /// The listener's recording: the leveled voice, or the raw one when leveling is missing.
        public var ownVoice: @Sendable (_ marginId: String) -> URL?
        /// A friend's recording.
        public var friendVoice: @Sendable (_ marginId: String) -> URL?
        /// Words to read when a recording is missing.
        public var words: @Sendable (_ marginId: String) -> String?

        public init(
            leadIn: @escaping @Sendable (String) -> (url: URL, marginMs: Int)?,
            ownVoice: @escaping @Sendable (String) -> URL?,
            friendVoice: @escaping @Sendable (String) -> URL?,
            words: @escaping @Sendable (String) -> String?
        ) {
            self.leadIn = leadIn
            self.ownVoice = ownVoice
            self.friendVoice = friendVoice
            self.words = words
        }
    }

    public struct Rendered: Equatable, Sendable {
        public var audioURL: URL
        public var durationMs: Int
        /// One chapter per Margin (`ListenBackItem.chapterId`) after an opening one, with the script's words as segments.
        public var timeline: MediaTimeline
        /// Where each Margin's own part (the tone, then the voice or "You wrote") starts, by Margin id: the Now pane
        /// counts down the lead-in to it.
        public var marginStartsMs: [String: Int] = [:]
        /// The planner's gaps, where the file is silent: the player moves from the opening onto the whole week only in
        /// one of them (#6498, `ListenBackOpening.handover`).
        public var quietRangesMs: [Range<Int>] = []
        /// How far into `plan.parts` this file reaches, and what the rest of the week continues from.
        public var continuation = Continuation()
        /// An opening's file only (#6498): where its ending pause ends and its trailing silence starts. The whole week
        /// takes the opening's file up to here, so the silence is never in it. Nil for a file that holds the week's end.
        public var openingEndMs: Int?
    }

    /// What a render of the rest picks up from (#6498): the parts rendered, and the chapters and words so far.
    public struct Continuation: Equatable, Sendable {
        public var partsRendered = 0
        var chapters: [ChapterMark] = []
        var openingWords: [String] = []
        var currentMarginId: String?
        public init() {}
    }

    struct ChapterMark: Equatable, Sendable {
        var id: String
        var title: String
        var startMs: Int
        var words: [String]
    }

    public enum Failure: Error, Equatable {
        case nothingToPlay
        case exportFailed
        case noSpace
    }

    /// Room the render wants before it starts.
    public static let neededBytes: Int64 = 40 * 1_024 * 1_024
    static let leadInFadeMs = 1_000

    /// Speaks one line into a file in the listener's chosen voice (Phonon), given the line and a folder for its file; nil
    /// when that voice can't read it now (not chosen, not downloaded, too hot, another language), and the iPhone voice
    /// reads the line instead. The renderer owns the file it returns and deletes it once the week is written.
    public typealias LineVoice = @Sendable (_ text: String, _ folder: URL) async -> URL?

    private let voiceIdentifier: String?
    private let lineVoice: LineVoice?

    /// `lineVoice`: the listener's chosen voice for the spoken lines (Cole, 2026-12-16: the week is made after Play, in
    /// Phonon); nil reads every line in the iPhone voice.
    public init(voiceIdentifier: String? = nil, lineVoice: LineVoice? = nil) {
        self.voiceIdentifier = voiceIdentifier
        self.lineVoice = lineVoice
    }

    /// Renders `plan` into `outputURL`, using `workFolder` for the spoken lines. Throws `CancellationError` when cancelled
    /// (the partial file is removed); pauses while the phone is hot.
    ///
    /// The week can be made in two goes (#6498): `throughPart` stops after that many parts (the opening, which plays at
    /// once), and `continuing` renders the rest after an earlier render's file, which goes in first unchanged, so the
    /// longer file has the same sound at the same times and its chapters carry on from the earlier ones.
    public func render(
        plan: ListenBackPlan, sources: Sources, workFolder: URL, outputURL: URL,
        throughPart: Int? = nil, continuing earlier: Rendered? = nil
    ) async throws -> Rendered {
        #if canImport(AVFoundation)
        let files = FileManager.default
        try files.createDirectory(at: workFolder, withIntermediateDirectories: true)
        if let free = (try? workFolder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage, free < Self.neededBytes {
            throw Failure.noSpace
        }
        let tone = workFolder.appendingPathComponent("tone.wav")
        try SharedMarginCue.doubleChimeWAVData().write(to: tone, options: .atomic)
        let voice = SystemVoiceChunkRenderer()

        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw Failure.exportFailed
        }
        let mixParameters = AVMutableAudioMixInputParameters(track: track)
        var cursor = CMTime.zero
        var chapterStarts: [ChapterMark] = earlier?.continuation.chapters ?? []
        var lineIndex = 0
        var marginStarts: [String: Int] = earlier?.marginStartsMs ?? [:]
        var quietRanges: [Range<Int>] = earlier?.quietRangesMs ?? []

        func ms(_ time: CMTime) -> Int { Int((CMTimeGetSeconds(time) * 1_000).rounded()) }
        func time(_ ms: Int) -> CMTime { CMTime(value: CMTimeValue(ms), timescale: 1_000) }

        /// Appends `range` of the file's first audio track. False when the file can't be read.
        func append(_ url: URL, range: CMTimeRange? = nil) async -> CMTimeRange? {
            let asset = AVURLAsset(url: url)
            guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                  let duration = try? await asset.load(.duration) else { return nil }
            let whole = CMTimeRange(start: .zero, duration: duration)
            let wanted = (range ?? whole).intersection(whole)
            guard wanted.duration > .zero else { return nil }
            do {
                try track.insertTimeRange(wanted, of: source, at: cursor)
            } catch { return nil }
            let placed = CMTimeRange(start: cursor, duration: wanted.duration)
            cursor = CMTimeAdd(cursor, wanted.duration)
            return placed
        }

        /// A file of `gapMs` of silence in the work folder, written once per length; nil when it can't be written.
        func silence(_ gapMs: Int) -> URL? {
            let url = workFolder.appendingPathComponent("silence-\(gapMs).caf")
            if files.fileExists(atPath: url.path) { return url }
            guard gapMs > 0, let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) else { return nil }
            let frames = AVAudioFrameCount(44_100 * gapMs / 1_000)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
                  let channel = buffer.floatChannelData?[0] else { return nil }
            buffer.frameLength = frames
            channel.update(repeating: 0, count: Int(frames))
            // The file closes when it goes out of scope here, before it is read.
            do {
                let file = try AVAudioFile(forWriting: url, settings: format.settings)
                try file.write(from: buffer)
            } catch {
                try? files.removeItem(at: url)
                return nil
            }
            return url
        }

        var chosenVoiceFiles: [URL] = []
        let chosenVoiceFolder = workFolder.appendingPathComponent("chosen-voice", isDirectory: true)
        // The spoken lines, in either voice, are only parts of the episode: gone once it is written, stopped or failed.
        // The tone stays for the next render.
        defer {
            for file in chosenVoiceFiles { try? files.removeItem(at: file) }
            try? files.removeItem(at: chosenVoiceFolder)
            for index in 0...lineIndex { try? files.removeItem(at: workFolder.appendingPathComponent("line-\(index).caf")) }
        }
        func speak(_ text: String) async -> Bool {
            lineIndex += 1
            if let lineVoice {
                try? files.createDirectory(at: chosenVoiceFolder, withIntermediateDirectories: true)
                if let made = await lineVoice(text, chosenVoiceFolder) {
                    chosenVoiceFiles.append(made)
                    if await append(made) != nil { return true }
                }
            }
            let file = workFolder.appendingPathComponent("line-\(lineIndex).caf")
            guard (try? await voice.render(text: text, voiceIdentifier: voiceIdentifier, matching: tone, to: file, timeout: 20)) != nil else {
                return false
            }
            return await append(file) != nil
        }

        var currentChapter: String? = earlier?.continuation.currentMarginId
        var openingWords: [String] = earlier?.continuation.openingWords ?? []
        let firstPart = min(earlier?.continuation.partsRendered ?? 0, plan.parts.count)
        let endPart = min(max(throughPart ?? plan.parts.count, firstPart), plan.parts.count)
        if let earlier {
            // The opening, as it was heard, through its ending pause: its times stay the times of the whole week. Its
            // trailing silence stays out.
            let through = earlier.openingEndMs.map { CMTimeRange(start: .zero, end: time($0)) }
            guard await append(earlier.audioURL, range: through) != nil else { throw Failure.exportFailed }
        }
        // An opening (a render that stops before the week's end) ends in a one-second pause, then up to two minutes of
        // silence the player plays while the rest is made (Design update on #6498, 2026-12-19).
        let isOpening = endPart < plan.parts.count
        func quiet(_ gapMs: Int) async {
            // Real silent samples, not an empty stretch: an export drops an empty stretch at the end of a file, and
            // the opening ends in a gap, where the player moves onto the whole week (#6498).
            if let file = silence(gapMs), let placed = await append(file) {
                quietRanges.append(ms(placed.start)..<ms(placed.end))
            } else {
                composition.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: time(gapMs)))
                quietRanges.append(ms(cursor)..<(ms(cursor) + gapMs))
                cursor = CMTimeAdd(cursor, time(gapMs))
            }
        }
        var endsInPause = false
        for (index, part) in zip(firstPart..<endPart, plan.parts[firstPart..<endPart]) {
            try Task.checkCancellation()
            try await Self.waitWhileHot()
            if part.marginId != currentChapter, let id = part.marginId {
                currentChapter = id
                let title = plan.stops.first { $0.candidate.marginId == id }?.chapterTitle ?? ""
                chapterStarts.append(ChapterMark(id: ListenBackItem.chapterId(marginId: id), title: title, startMs: ms(cursor), words: []))
            }
            // The closing line stays in the last Margin's chapter, so a thought at the end answers that Margin.
            func note(_ words: String) {
                if chapterStarts.isEmpty { openingWords.append(words) } else { chapterStarts[chapterStarts.count - 1].words.append(words) }
            }
            switch part.segment {
            case .line(let text):
                if await speak(text) { note(text) }
            case .tone:
                if let id = part.marginId, marginStarts[id] == nil { marginStarts[id] = ms(cursor) }
                _ = await append(tone)
            case .gap(let gapMs):
                let last = isOpening && index == endPart - 1
                await quiet(last ? max(gapMs, ListenBackOpening.endingPauseMs) : gapMs)
                endsInPause = last
            case .leadInAudio(let id):
                guard let source = sources.leadIn(id) else { break }
                let leadMs = ListeningMoment.rule(for: .listenBack).leadInMs
                let start = max(0, source.marginMs - leadMs)
                guard source.marginMs > start,
                      let placed = await append(source.url, range: CMTimeRange(start: time(start), end: time(source.marginMs))) else { break }
                let fade = min(time(Self.leadInFadeMs), placed.duration)
                mixParameters.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: CMTimeRange(start: placed.start, duration: fade))
            case .marginAudio(let id):
                if let url = sources.ownVoice(id), await append(url) != nil { break }
                if let words = sources.words(id), !words.isEmpty, await speak("You said: \(words)") { note(words) }
            case .friendAudio(let id):
                if let url = sources.friendVoice(id), await append(url) != nil { break }
                if let words = sources.words(id), !words.isEmpty, await speak(words) { note(words) }
            }
        }
        guard cursor > .zero, !chapterStarts.isEmpty else { throw Failure.nothingToPlay }
        var openingEndMs: Int?
        if isOpening {
            if !endsInPause { await quiet(ListenBackOpening.endingPauseMs) }
            openingEndMs = ms(cursor)
            // Not a quiet range: the move happens at the ending pause's middle, never later in this silence.
            let chunkMs = 10_000
            for _ in 0..<(ListenBackOpening.trailingSilenceMs / chunkMs) {
                if let file = silence(chunkMs), await append(file) != nil { continue }
                composition.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: time(chunkMs)))
                cursor = CMTimeAdd(cursor, time(chunkMs))
            }
        }

        let mix = AVMutableAudioMix()
        mix.inputParameters = [mixParameters]
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw Failure.exportFailed
        }
        exporter.audioMix = mix
        let temporary = outputURL.deletingLastPathComponent().appendingPathComponent("week.tmp-\(UUID().uuidString.lowercased()).m4a")
        try files.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try Task.checkCancellation()
            try await exporter.export(to: temporary, as: .m4a)
            try Task.checkCancellation()
        } catch {
            try? files.removeItem(at: temporary)
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw Failure.exportFailed
        }
        try? files.removeItem(at: outputURL)
        try files.moveItem(at: temporary, to: outputURL)

        let durationMs = ms(cursor)
        var continuation = Continuation()
        continuation.partsRendered = endPart
        continuation.chapters = chapterStarts
        continuation.openingWords = openingWords
        continuation.currentMarginId = currentChapter
        return Rendered(audioURL: outputURL, durationMs: durationMs,
                        timeline: Self.timeline(opening: openingWords, chapters: chapterStarts, durationMs: durationMs),
                        marginStartsMs: marginStarts, quietRangesMs: quietRanges, continuation: continuation,
                        openingEndMs: openingEndMs)
        #else
        throw Failure.exportFailed
        #endif
    }

    /// The timeline the Timeline pane and Skim read: an opening segment, then one segment and one chapter per Margin.
    static func timeline(opening: [String], chapters: [ChapterMark], durationMs: Int) -> MediaTimeline {
        var segments: [MediaTimelineSegment] = []
        var timelineChapters: [MediaTimelineChapter] = []
        var characters = 0
        func addSegment(id: String, start: Int, end: Int, words: [String]) {
            let text = words.joined(separator: " ")
            segments.append(MediaTimelineSegment(id: id, startMs: start, endMs: max(start, end), startChar: characters,
                                                 endChar: characters + text.count, text: text))
            characters += text.count + 1
        }
        let firstStart = chapters.first?.startMs ?? durationMs
        if firstStart > 0 { addSegment(id: "lb-opening-segment", start: 0, end: firstStart, words: opening) }
        for (index, chapter) in chapters.enumerated() {
            let end = index + 1 < chapters.count ? chapters[index + 1].startMs : durationMs
            let segmentId = "\(chapter.id)-segment"
            addSegment(id: segmentId, start: chapter.startMs, end: end, words: chapter.words)
            timelineChapters.append(MediaTimelineChapter(id: chapter.id, title: chapter.title, startMs: chapter.startMs,
                                                         transcriptSegmentId: segmentId))
        }
        return MediaTimeline(segments: segments, chapters: timelineChapters, durationMs: durationMs)
    }

    /// Rendering pauses while the phone is at `.serious` or hotter, and goes on when it cools.
    static func waitWhileHot() async throws {
        while ProcessInfo.processInfo.thermalState == .serious || ProcessInfo.processInfo.thermalState == .critical {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }
}
