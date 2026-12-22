import Foundation

/// Recognised words for an episode's spot checks, read from a file instead of the phone's recogniser (#6800). Only a
/// Debug build's launch value reaches it (`UITestingHooks.spotCheckWordsFixture`, environment value `SPOKEN_MARGINS_UI_TEST_SPOT_CHECK_WORDS`): a simulator's recogniser fails
/// (kAFAssistantErrorDomain 1101), so the Test Desk feeds words heard elsewhere to the real aligner and screens.
///
/// The file is a JSON list of windows: `[{"startMs":0,"endMs":30000,"words":[{"startMs":120,"endMs":480,"text":"Today"}]}]`,
/// times in the episode.
public struct SpotCheckWordsFixture: Sendable {
    struct Window: Decodable, Sendable {
        var startMs: Int
        var endMs: Int
        var words: [Word]
    }
    struct Word: Decodable, Sendable {
        var startMs: Int
        var endMs: Int
        var text: String
    }

    let windows: [Window]
    /// How far a requested start may be from a window in the file: a duration read another way moves the starts a
    /// little (6,945,000 ms in the feed, 6,944,418 in the file).
    public static let toleranceMs = 5_000

    public init(data: Data) throws {
        windows = try JSONDecoder().decode([Window].self, from: data).sorted { $0.startMs < $1.startMs }
    }

    /// The words of the window nearest `startMs`, moved to start there, as the recogniser would answer; no words when the
    /// file has no window close enough (a window that heard nothing).
    public func timeline(startMs: Int, lengthMs: Int, durationMs: Int) -> TranscriptTimeline {
        let nearest = windows.min { abs($0.startMs - startMs) < abs($1.startMs - startMs) }
        guard let window = nearest, abs(window.startMs - startMs) <= Self.toleranceMs else {
            return TranscriptTimeline(segments: [], chapters: [], durationMs: durationMs)
        }
        let shift = startMs - window.startMs
        let end = startMs + lengthMs
        let segments = window.words.enumerated().compactMap { index, word -> MediaTimelineSegment? in
            let start = word.startMs + shift
            guard start >= startMs, start < end else { return nil }
            return MediaTimelineSegment(id: "fixture-\(index)", startMs: start, endMs: max(start + 1, word.endMs + shift), text: word.text)
        }
        return TranscriptTimeline(segments: segments, chapters: [], durationMs: durationMs)
    }
}
