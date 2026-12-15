import Foundation
import SessionKit

/// What an episode's own web page adds to the episode (#6304): a timed transcript and, for an episode whose feed gave
/// none, the chapter list from its show notes.
public struct EpisodePageExtras: Equatable, Sendable {
    public var transcript: TranscriptTimeline?
    public var chapters: PublisherChapterCollection?

    public init(transcript: TranscriptTimeline? = nil, chapters: PublisherChapterCollection? = nil) {
        self.transcript = transcript
        self.chapters = chapters
    }

    public var isEmpty: Bool { transcript == nil && chapters == nil }

    /// The transcript's words, one passage a paragraph, without the page around it (show notes, pulled quotes, links).
    /// The page's times are not used as the episode's: they are often the video's, minutes off the podcast audio (the
    /// Cognitive Revolution page puts its outro at 1:20:40, the feed's chapters at 1:15:48), so the text is lined up
    /// with the audio by `LinkedPageTranscriptMapper` (#5712) instead.
    public var transcriptText: String? {
        guard let transcript else { return nil }
        let text = transcript.segments.map(\.text).joined(separator: "\n\n")
        return text.isEmpty ? nil : text
    }
}

/// Reads an episode page (the feed item's `<link>`) for a transcript and chapters (#6304).
///
/// Many shows publish their transcript only on the episode's web page, not in the feed: The Cognitive Revolution's
/// pages carry a "Transcript" section where each paragraph starts with a time such as `[04:38]`, and the show notes
/// list chapters as `(02:46) Legacy ERP systems`. Pages differ, so this reads the shape, not one site: lines that start
/// with a time, in brackets, parentheses or bare. A run of such lines whose times only go forward is one list; the
/// page's longest run by words is the transcript when it reads like speech (many lines, many words a line). A short
/// run of short titles is a chapter list. A page with neither gives nothing, never a guess.
public enum EpisodePageReader {
    /// Pages bigger than this are not read (a real episode page with a full transcript is well under 1 MB).
    public static let maximumPageBytes = 5 * 1_024 * 1_024
    /// The fewest timed paragraphs that make a transcript.
    static let minimumTranscriptSegments = 8
    /// The fewest words a transcript holds in all.
    static let minimumTranscriptWords = 300
    /// The fewest words a timed paragraph holds on average; chapter titles average three to six.
    static let minimumWordsPerSegment = 12
    static let maximumSegments = 20_000

    private static let time = #"(?:\d{1,2}:)?\d{1,3}:\d{2}(?:\.\d{1,3})?"#
    private static let stampedLine = try! NSRegularExpression(
        // A bracketed time may touch its words ("[02:46]Deepgram: …"); a bare one needs a space or a dash after it.
        pattern: #"^\s*(?:\[("# + time + #")\]|\(("# + time + #")\)|("# + time + #")(?=\s|$|[-–—:|]))\s*(?:[-–—|:]\s*)?(.*?)\s*$"#
    )

    public static func read(html: String, itemId: String, durationMs: Int?) -> EpisodePageExtras {
        guard html.utf8.count <= maximumPageBytes else { return EpisodePageExtras() }
        let lines = TimestampedDescriptionChapterParser.plainTextLines(from: html)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let runs = stampedRuns(in: lines)
        let best = runs.max { $0.wordCount < $1.wordCount }
        let transcript = best.flatMap { $0.readsAsSpeech ? timeline(from: $0, itemId: itemId, durationMs: durationMs) : nil }
        return EpisodePageExtras(transcript: transcript, chapters: chapterList(in: runs))
    }

    /// The page's chapter list: its longest run of short titled lines, three or more. Only a run counts, so a lone
    /// time in the page around it ("4:00 PM" beside an event) never becomes a chapter, and a run that reads as
    /// speech (a transcript, or a few timed paragraphs) is never a list.
    static func chapterList(in runs: [Run]) -> PublisherChapterCollection? {
        let lists = runs.compactMap { run -> [PublisherChapter]? in
            // Judged on the timed lines alone, so prose that follows a list never makes it read as speech.
            guard run.titleWordCount < run.segments.count * minimumWordsPerSegment else { return nil }
            var seen: Set<Int> = []
            let chapters = run.segments.compactMap { segment -> PublisherChapter? in
                let title = segment.title
                guard title.contains(where: \.isLetter), title.range(of: #"^(?i)[ap]\.?m\.?\b"#, options: .regularExpression) == nil,
                      !title.lowercased().hasPrefix("http"), seen.insert(segment.startMs).inserted else { return nil }
                return PublisherChapter(title: String(title.prefix(240)), startMs: segment.startMs)
            }
            return chapters.count >= 3 ? chapters : nil
        }
        guard let longest = lists.max(by: { $0.count < $1.count }) else { return nil }
        return PublisherChapterCollection(source: .timestampedDescription, chapters: longest)
    }

    struct Segment {
        var startMs: Int
        var text: String
        /// The words on the time's own line: a chapter's title, without anything that followed it.
        var title: String
    }

    struct Run {
        var segments: [Segment] = []
        /// Whether lines with no time still join the last paragraph: a short heading-like line closes it, so a
        /// footer or a sponsor read after the list is never glued onto its last entry.
        var open = true
        var wordCount: Int { segments.reduce(0) { $0 + words(in: $1.text) } }
        var titleWordCount: Int { segments.reduce(0) { $0 + words(in: $1.title) } }
        var readsAsSpeech: Bool {
            segments.count >= EpisodePageReader.minimumTranscriptSegments
                && wordCount >= EpisodePageReader.minimumTranscriptWords
                && wordCount >= segments.count * EpisodePageReader.minimumWordsPerSegment
        }
    }

    /// How far back a time may step inside a long run and still belong to it: an auto-made transcript sometimes has
    /// one stamp a few seconds out of order. A bigger step back starts a new list (a transcript after the chapters).
    static let toleratedStepBackMs = 30_000

    /// Groups stamped lines into runs whose times go forward. A line with no time joins the paragraph above it
    /// (a transcript that puts the time on a line of its own, then the words) until a short heading-like line.
    static func stampedRuns(in lines: [String]) -> [Run] {
        var runs: [Run] = []
        var current: Run?
        for line in lines {
            if let (startMs, rest) = stamp(line) {
                let segment = Segment(startMs: startMs, text: rest, title: rest)
                if var run = current, let last = run.segments.last, run.segments.count < maximumSegments,
                   startMs >= last.startMs
                    || (run.segments.count >= minimumTranscriptSegments && last.startMs - startMs <= toleratedStepBackMs) {
                    run.segments.append(segment)
                    run.open = true
                    current = run
                } else {
                    if let current { runs.append(current) }
                    current = Run(segments: [segment])
                }
            } else if var run = current, run.open, !run.segments.isEmpty {
                if words(in: line) > 4 || run.segments[run.segments.count - 1].text.isEmpty {
                    let last = run.segments.count - 1
                    run.segments[last].text = [run.segments[last].text, line].filter { !$0.isEmpty }.joined(separator: " ")
                } else {
                    run.open = false
                }
                current = run
            }
        }
        if let current { runs.append(current) }
        return runs
    }

    private static func stamp(_ line: String) -> (Int, String)? {
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = stampedLine.firstMatch(in: line, range: range),
              let timeRange = (1...3).compactMap({ Range(match.range(at: $0), in: line) }).first,
              let startMs = PodcastChapterTimeParser.milliseconds(String(line[timeRange])) else { return nil }
        let rest = Range(match.range(at: 4), in: line).map { String(line[$0]) } ?? ""
        return (startMs, rest.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func timeline(from run: Run, itemId: String, durationMs: Int?) -> TranscriptTimeline? {
        // Paragraphs that share a time are one passage (a page may split a long answer under one stamp).
        var segments: [Segment] = []
        for segment in run.segments where !segment.text.isEmpty {
            if let last = segments.last, last.startMs == segment.startMs {
                segments[segments.count - 1].text = last.text + " " + segment.text
            } else {
                segments.append(segment)
            }
        }
        guard !segments.isEmpty else { return nil }
        var timed: [MediaTimelineSegment] = []
        for (index, segment) in segments.enumerated() {
            let next = index + 1 < segments.count ? segments[index + 1].startMs : nil
            // The last paragraph runs to the end of the episode, or about as long as it takes to say.
            let spoken = max(1_000, words(in: segment.text) * 400)
            let endMs = next ?? max(segment.startMs + 1, min(durationMs ?? Int.max, segment.startMs + spoken))
            timed.append(MediaTimelineSegment(
                id: "transcript-\(itemId)-page-\(String(format: "%04d", index + 1))",
                startMs: segment.startMs,
                endMs: max(segment.startMs + 1, endMs),
                text: segment.text
            ))
        }
        return TranscriptTimeline(segments: timed, chapters: [], durationMs: durationMs ?? timed.last?.endMs)
    }

    static func words(in text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }
}

extension EpisodePageReader {
    /// The episode page to read for an item the listener just started, or nil (#6304). Read only for an episode with
    /// audio whose page is a public https link of its own (never the audio file, never an episode from a private
    /// feed, never a link holding a secret), and only while it still lacks a transcript or chapters.
    public static func pageToRead(for item: LibraryItemSummary, hasChapters: Bool) -> URL? {
        guard item.deletedAt == nil, item.fromPrivateFeed != true,
              let media = item.media, media.sourceType == .remoteStream || media.sourceType == .nativeMediaFile,
              let audio = media.url, !audio.isEmpty,
              item.transcriptId == nil || !hasChapters,
              let reference = item.externalReference?.trimmingCharacters(in: .whitespacesAndNewlines),
              reference != audio,
              ShareableLinkPolicy.shareableLink(reference) != nil,
              let url = URL(string: reference), url.scheme?.lowercased() == "https", !(url.host ?? "").isEmpty
        else { return nil }
        let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "aac", "ogg", "oga", "opus", "wav", "flac", "mp4"]
        guard !audioExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }
}
