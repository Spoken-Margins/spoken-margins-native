import Foundation

/// One short stretch of an episode, transcribed on the device. `timeline` carries times in the episode, not in the
/// window, as `SourceTranscriptionClient.transcribeSourceAudioWindow` returns them.
public struct SpotCheckWindow: Equatable, Sendable {
    public var startMs: Int
    public var endMs: Int
    public var timeline: TranscriptTimeline
    /// Why the transcriber failed on this window ("kAFAssistantErrorDomain 1101"), nil when it answered. A failed
    /// window heard nothing, as music does, but says nothing about whether the text matches (#6800).
    public var failure: String?

    public init(startMs: Int, endMs: Int, timeline: TranscriptTimeline, failure: String? = nil) {
        self.startMs = startMs
        self.endMs = endMs
        self.timeline = timeline
        self.failure = failure
    }

    /// Whether the transcriber recognised any words here. A window that failed (a dropped stream, no speech model)
    /// comes back empty, as an intro of music does, so an empty window never proves a page wrong on its own.
    public var heardWords: Bool { !PublisherAudioAligner.recognisedWords(in: timeline).isEmpty }
}

/// The result of lining up a page's text with spot checks of an episode that reads it (#5712).
public enum SpotCheckAlignment: Equatable, Sendable {
    /// Enough windows were found in the text; the map's segments are the page's sentences.
    case aligned(TranscriptTimeline, anchoredWindows: Int, totalWindows: Int)
    /// Too few windows were found in the text: the episode doesn't read this page.
    case noMatch(anchoredWindows: Int, totalWindows: Int)

    public var timeline: TranscriptTimeline? {
        if case .aligned(let timeline, _, _) = self { return timeline }
        return nil
    }

    /// How many windows were found in the text, aligned or not.
    public var anchoredWindows: Int {
        switch self {
        case .aligned(_, let anchored, _), .noMatch(let anchored, _): return anchored
        }
    }

    /// A short reason for diagnostics.
    public var status: String {
        switch self {
        case .aligned(let timeline, let anchored, let total):
            return "aligned(\(anchored) of \(total) windows, \(timeline.segments.count) sentences)"
        case .noMatch(let anchored, let total):
            return "no_match(\(anchored) of \(total) windows)"
        }
    }
}

/// How long a run that lined up no page keeps its answer (#5712). Either way the episode is settled for this launch, so
/// opening it again hears nothing more until the app starts again.
public enum SpotCheckNoMatchVerdict: Equatable, Sendable {
    /// No window that heard nothing could have changed the answer: these pages aren't the episode's text, for good.
    case acrossLaunches
    /// Windows that heard nothing (a failed read, music, silence) could hide the match: the next launch tries again.
    case thisLaunch
}

/// Lines up a page's text with an episode from short spot checks instead of a transcript of the whole recording (#5712).
///
/// The owner's idea (2026-12-02): "could we just spot check and realign instead of doing everything?" A narration or a
/// published transcript is read at a fairly steady pace, so a 30-second window every few minutes is enough to pin the
/// text to the recording. Each window's recognised words are matched to the page with `PublisherAudioAligner`'s word
/// matcher (unique word triples in order, then the words between them). Every sentence then gets its time from the
/// matched words around it: exact inside a window, read off the pace between windows elsewhere.
///
/// Where the pace between two windows differs from the episode's own pace (a skipped section, an aside, an ad), or a
/// window found nothing, `nextWindowStarts` asks for another window in that gap, and the caller transcribes it and
/// aligns again. The page is the referee of its own choice: a page the episode doesn't read anchors too few windows and
/// comes back `noMatch`, so a wrong link costs one page read and changes nothing.
public enum SpotCheckAligner {
    /// The start of every segment id a spot-checked timeline has, so the player can say its timing is approximate (#6800).
    public static let segmentIdPrefix = "linked-page-"
    /// How long each spot check is.
    public static let windowLengthMs = 30_000
    /// The space between first-pass windows. A 2-hour episode gets 33 windows, about 16 minutes of audio.
    public static let firstPassSpacingMs = 4 * 60_000
    /// The most windows one episode gets, refinements included.
    public static let maximumWindows = 64
    /// A window counts when this many of its words matched the page.
    static let minimumMatchesPerWindow = 8
    /// The share of windows that must be found in the page. Intros, outros, ads and sponsor reads find nothing, so
    /// half is enough; a different page finds almost none.
    public static let minimumAnchoredFraction = 0.5
    /// A gap whose pace is off the episode's by more than this share gets another window.
    static let paceTolerance = 0.2

    /// The first pass: windows spread evenly from the start to the end of the episode.
    public static func firstPassStarts(durationMs: Int) -> [Int] {
        guard durationMs > 0 else { return [] }
        // Windows never overlap: words heard twice would stop being unique and could pull the map backwards.
        guard durationMs >= windowLengthMs * 2 else { return [0] }
        let usable = durationMs - windowLengthMs
        let count = max(2, Int((Double(durationMs) / Double(firstPassSpacingMs)).rounded(.up)) + 1)
        return (0..<count).map { usable * $0 / (count - 1) }
    }

    /// The few first-pass windows heard before the rest (#5712): spread through the middle of the episode, where an
    /// intro, an outro or an ad is least likely, so a page none of them is found in costs these and no more.
    public static let probeCount = 3

    public static func probeStarts(from firstPass: [Int]) -> [Int] {
        guard firstPass.count > probeCount else { return firstPass }
        let picks = (1...probeCount).map { firstPass[firstPass.count * $0 / (probeCount + 1)] }
        var seen = Set<Int>()
        return picks.filter { seen.insert($0).inserted }
    }

    /// Transcribes the windows at `starts`, in order. A window that fails (silence, music, a start past the real end
    /// of a file whose feed overstates its length) comes back as a window that found nothing, which is what the
    /// aligner expects of an intro or an ad, so one bad window never costs the others. Only an error `stopsTheRun`
    /// says is about the run itself (offline, cancelled) is thrown. `attempted` hears every start before it is tried,
    /// so the caller can clean up after a stop.
    public static func collectWindows(
        isolation: isolated (any Actor)? = #isolation,
        starts: [Int],
        durationMs: Int,
        stopsTheRun: (Error) -> Bool,
        attempted: (Int) -> Void = { _ in },
        transcribe: (_ startMs: Int, _ lengthMs: Int) async throws -> TranscriptTimeline
    ) async throws -> [SpotCheckWindow] {
        var windows: [SpotCheckWindow] = []
        for start in starts where start >= 0 && start < durationMs {
            try Task.checkCancellation()
            let end = min(durationMs, start + windowLengthMs)
            attempted(start)
            let timeline: TranscriptTimeline
            var failure: String?
            do {
                timeline = try await transcribe(start, end - start)
            } catch {
                if stopsTheRun(error) || error is CancellationError { throw error }
                timeline = TranscriptTimeline(segments: [], chapters: [], durationMs: durationMs)
                failure = failureName(error)
            }
            windows.append(SpotCheckWindow(startMs: start, endMs: end, timeline: timeline, failure: failure))
        }
        return windows
    }

    /// The error's domain and code, never its message: enough to tell a recogniser that can't run from one that heard
    /// no words, with nothing of the listener's in it.
    static func failureName(_ error: Error) -> String {
        let error = error as NSError
        return "\(error.domain) \(error.code)"
    }

    /// The recogniser's failure when it, not the text, is why nothing lined up (#6800): no window heard a word and at
    /// least one failed. Then the run is no verdict on the page; it is tried again later. Nil otherwise.
    public static func recognitionFailure(in windows: [SpotCheckWindow]) -> String? {
        guard !windows.isEmpty, !windows.contains(where: \.heardWords) else { return nil }
        return windows.lazy.compactMap(\.failure).first
    }

    /// The verdict when no page holds any probe window: lasting only when every probe window heard words, since one
    /// that heard nothing could have been the window a page was found in.
    public static func probeNoMatchVerdict(probe: [SpotCheckWindow]) -> SpotCheckNoMatchVerdict {
        noMatchVerdict(windows: probe, bestAnchoredWindows: 0, windowsNeeded: 1)
    }

    /// The verdict when no page lines up after the first pass: lasting only when the page that came closest would
    /// still miss the line had every window that heard nothing been found in it. Failed windows count in the share,
    /// so a few of them can sink the right page while most windows still heard words.
    public static func firstPassNoMatchVerdict(windows: [SpotCheckWindow], bestAnchoredWindows: Int) -> SpotCheckNoMatchVerdict {
        let needed = max(2, Int((Double(windows.count) * minimumAnchoredFraction).rounded(.up)))
        return noMatchVerdict(windows: windows, bestAnchoredWindows: bestAnchoredWindows, windowsNeeded: needed)
    }

    private static func noMatchVerdict(windows: [SpotCheckWindow], bestAnchoredWindows: Int, windowsNeeded: Int) -> SpotCheckNoMatchVerdict {
        let unheard = windows.filter { !$0.heardWords }.count
        return bestAnchoredWindows + unheard >= windowsNeeded ? .thisLaunch : .acrossLaunches
    }

    public struct Result: Equatable, Sendable {
        public var alignment: SpotCheckAlignment
        /// Where to check next, earliest first. Empty when the pace holds everywhere or the window budget is spent.
        public var nextWindowStarts: [Int]
    }

    public static func align(articleText: String, windows unsorted: [SpotCheckWindow], durationMs: Int) -> Result {
        let windows = unsorted.sorted { $0.startMs < $1.startMs }
        let article = Array(articleText)
        let articleWords = PublisherAudioAligner.words(in: article)
        let sentences = PublisherAudioAligner.sentences(in: article, words: articleWords)
        guard !sentences.isEmpty, !windows.isEmpty, durationMs > 0 else {
            return Result(alignment: .noMatch(anchoredWindows: 0, totalWindows: windows.count), nextWindowStarts: [])
        }

        // Every window's words, in time order, remembering which window each came from.
        var spoken: [PublisherAudioAligner.SpokenWord] = []
        var windowOfSpoken: [Int] = []
        for (index, window) in windows.enumerated() {
            let words = PublisherAudioAligner.recognisedWords(in: window.timeline)
            spoken += words
            windowOfSpoken += Array(repeating: index, count: words.count)
        }
        var sentenceByWord = [Int](repeating: -1, count: articleWords.count)
        for (index, sentence) in sentences.enumerated() {
            for word in sentence.wordRange { sentenceByWord[word] = index }
        }
        let matches = PublisherAudioAligner.match(articleWords.map(\.normalized), spoken, sentenceByWord: sentenceByWord)

        // A window with only a few matched words is noise (common phrases), not a place in the page.
        var matchesByWindow = [[(word: Int, ms: Int)]](repeating: [], count: windows.count)
        for (word, match) in matches.enumerated() {
            guard let match else { continue }
            matchesByWindow[windowOfSpoken[match]].append((word, spoken[match].startMs))
        }
        let anchoredWindows = matchesByWindow.indices.filter { matchesByWindow[$0].count >= minimumMatchesPerWindow }
        let anchors = anchoredWindows.flatMap { matchesByWindow[$0] }.sorted { $0.word < $1.word }

        guard anchoredWindows.count >= 2,
              Double(anchoredWindows.count) / Double(windows.count) >= minimumAnchoredFraction,
              let first = anchors.first, let last = anchors.last, last.ms > first.ms, last.word > first.word else {
            return Result(alignment: .noMatch(anchoredWindows: anchoredWindows.count, totalWindows: windows.count), nextWindowStarts: [])
        }
        // Positions are measured in letters, not words: a long word takes longer to say than a short one, so
        // reading time follows letters more closely than words.
        var letterPosition = [Int](repeating: 0, count: articleWords.count + 1)
        for (index, word) in articleWords.enumerated() {
            letterPosition[index + 1] = letterPosition[index] + word.normalized.count + 1
        }
        let msPerLetter = Double(last.ms - first.ms) / Double(letterPosition[last.word] - letterPosition[first.word])
        let msPerWord = Double(last.ms - first.ms) / Double(last.word - first.word)

        // The time each page word starts: matched words keep theirs, the rest are read off the pace around them.
        func time(ofWord word: Int) -> Double {
            let position = Double(letterPosition[word])
            if word <= first.word { return Double(first.ms) - (Double(letterPosition[first.word]) - position) * msPerLetter }
            if word >= last.word { return Double(last.ms) + (position - Double(letterPosition[last.word])) * msPerLetter }
            var low = 0
            var high = anchors.count - 1
            while high - low > 1 {
                let mid = (low + high) / 2
                if anchors[mid].word <= word { low = mid } else { high = mid }
            }
            let a = anchors[low]
            let b = anchors[high]
            let span = Double(letterPosition[b.word] - letterPosition[a.word])
            guard span > 0 else { return Double(a.ms) }
            return Double(a.ms) + Double(b.ms - a.ms) * (position - Double(letterPosition[a.word])) / span
        }

        // Sentences before the first window found anything, or after the last, are kept only while the recording
        // could still be reading them: a page's references or comments that the narrator skipped fall off the ends.
        var segments: [MediaTimelineSegment] = []
        var previousEndMs = 0
        for (index, sentence) in sentences.enumerated() {
            let start = time(ofWord: sentence.wordRange.lowerBound)
            let end = time(ofWord: sentence.wordRange.upperBound)
            guard start >= 0, end <= Double(durationMs) + msPerWord else { continue }
            let startMs = max(previousEndMs, Int(start.rounded()))
            guard startMs < durationMs else { continue }
            let endMs = max(startMs + 1, min(durationMs, Int(end.rounded())))
            previousEndMs = endMs
            segments.append(MediaTimelineSegment(
                id: "\(segmentIdPrefix)\(String(format: "%04d", index + 1))",
                startMs: startMs,
                endMs: endMs,
                startChar: sentence.startChar,
                endChar: sentence.endChar,
                text: String(article[sentence.startChar..<sentence.endChar])
            ))
        }
        let timeline = TranscriptTimeline(segments: segments, chapters: [], durationMs: durationMs)
        return Result(
            alignment: .aligned(timeline, anchoredWindows: anchoredWindows.count, totalWindows: windows.count),
            nextWindowStarts: nextStarts(windows: windows, matchesByWindow: matchesByWindow,
                                         anchoredWindows: anchoredWindows, letterPosition: letterPosition, msPerLetter: msPerLetter,
                                         durationMs: durationMs)
        )
    }

    /// Another window in the middle of every gap between found windows whose pace is off, or that a window in it
    /// failed to find, worst first, while the budget lasts. A gap's pace is off when it differs from the episode's or
    /// from a neighbouring gap's: a narrator who slows down halfway through a gap leaves that gap near the episode's
    /// average, but not near the gap before it.
    static func nextStarts(
        windows: [SpotCheckWindow],
        matchesByWindow: [[(word: Int, ms: Int)]],
        anchoredWindows: [Int],
        letterPosition: [Int],
        msPerLetter: Double,
        durationMs: Int
    ) -> [Int] {
        let room = maximumWindows - windows.count
        guard room > 0 else { return [] }
        struct Gap { var start: Int; var end: Int; var msPerLetter: Double; var deviationMs: Double; var missed: Bool }
        var gaps: [Gap] = []
        for (a, b) in zip(anchoredWindows, anchoredWindows.dropFirst()) {
            guard let leftLast = matchesByWindow[a].max(by: { $0.word < $1.word }),
                  let rightFirst = matchesByWindow[b].min(by: { $0.word < $1.word }) else { continue }
            let letters = Double(letterPosition[rightFirst.word] - letterPosition[leftLast.word])
            let actualMs = Double(rightFirst.ms - leftLast.ms)
            gaps.append(Gap(
                start: windows[a].endMs,
                end: windows[b].startMs,
                msPerLetter: letters > 0 ? actualMs / letters : .infinity,
                deviationMs: abs(actualMs - letters * msPerLetter),
                missed: windows.indices.contains { $0 > a && $0 < b }
            ))
        }
        func differs(_ pace: Double, from other: Double) -> Bool {
            guard pace.isFinite, other.isFinite, other > 0 else { return true }
            return abs(pace / other - 1) > paceTolerance
        }
        var wanted: [(start: Int, priority: Double)] = []
        for (index, gap) in gaps.enumerated() {
            guard gap.end - gap.start > windowLengthMs * 2 else { continue }
            let offFromEpisode = differs(gap.msPerLetter, from: msPerLetter)
            let offFromLeft = index > 0 && differs(gap.msPerLetter, from: gaps[index - 1].msPerLetter)
            let offFromRight = index + 1 < gaps.count && differs(gap.msPerLetter, from: gaps[index + 1].msPerLetter)
            guard offFromEpisode || offFromLeft || offFromRight || gap.missed else { continue }
            let start = (gap.start + gap.end) / 2 - windowLengthMs / 2
            guard start >= 0, start + windowLengthMs <= durationMs,
                  !windows.contains(where: { abs($0.startMs - start) < windowLengthMs }) else { continue }
            // Longer gaps can hide bigger errors; a gap with a failed window inside is as uncertain as its length.
            wanted.append((start, max(gap.deviationMs, gap.missed ? Double(gap.end - gap.start) / 4 : 0) + Double(gap.end - gap.start) / 100))
        }
        return wanted.sorted { $0.priority > $1.priority }.prefix(room).map(\.start).sorted()
    }
}
