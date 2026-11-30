import Foundation
import XCTest
@testable import SessionKit

/// #5524: in a prepared article, tapping "What it is missing" in the Timeline went to the top of "Footnotes", the chapter
/// before, and playback through it kept saying "Footnotes", while "Provenance" after it worked. The essay's last note
/// runs straight into the next heading, so the note's definition swallows that heading, the file leaves the definition
/// out, and the old rule gave the chapter the time of the last segment before it: the "Footnotes" heading.
///
/// The files here are built as `SupertonicPreparedAudioAssembler.writePCM` builds them (the plan with note chunks, without
/// the notes chapter's copies, a second of audio each), from the real Markdown import and its real map.
final class GeneratedTextChapterPlacementTests: XCTestCase {
    private let essay = """
    # An essay

    ## The essay

    The body says a thing.[^1] And another thing.[^2] It goes on for a while.

    ## Footnotes

    [^1]: First note.
    [^2]: Second note.
    ## What it is missing
    The missing part is here. It is long.

    It has a second paragraph too, long enough that the narrator reads it as a piece of its own and does not run it on into the heading that comes after it here.

    ## Provenance

    Where it came from, who wrote it down first, and how it reached this page by way of a long line of copies that each changed a word or two.
    """

    private struct Fixture {
        let text: String
        let map: ListeningMap
        let timeline: TranscriptTimeline
        func chapter(_ title: String) -> Chapter { map.chapters.first { $0.title == title }! }
    }

    private func fixture(_ markdown: String) throws -> Fixture {
        let parsed = try ObsidianMarkdownParser.parse(fileName: "essay.md", contents: markdown)
        let text = parsed.text
        let map = try XCTUnwrap(parsed.deterministicListeningMap(itemId: "item-essay"))
        let item = Item(id: "item-essay", title: "An essay", mediaType: "text", text: text, externalReference: nil, status: "ready")
        let projection = try XCTUnwrap(PreparedSpeechText(item: item, document: nil)).assemblyProjection(asides: true)
        let ordered = NarrationChunkPlanner.articlePlan(text, asides: true).chunks.enumerated()
            .filter { if case .definition? = $0.element.footnote { return false } else { return true } }
            .sorted { ($0.element.startOffset, $0.offset) < ($1.element.startOffset, $1.offset) }
            .map { $0.element }
        var assembled = AssembledNarrationTimeline(projection: projection, sourceText: text)
        var cursor = 0
        for chunk in ordered {
            assembled.append(startOffset: chunk.startOffset, sourceLength: chunk.sourceLength, text: chunk.text,
                             startMs: cursor, endMs: cursor + 1_000)
            cursor += 1_000
        }
        return Fixture(text: text, map: map,
                       timeline: TranscriptTimeline(segments: assembled.segments, chapters: [], durationMs: cursor))
    }

    /// The first words heard from `chapter`: the segment holding its first character, or the first one after it.
    private func firstHeardMs(_ chapter: Chapter, in timeline: TranscriptTimeline) -> Int? {
        timeline.segments.first { segment in
            guard let lower = segment.startChar, let upper = segment.endChar, lower < upper else { return false }
            return upper > chapter.startChar
        }?.startMs
    }

    func testEveryChapterStartsAtItsOwnFirstHeardWordsNotTheChapterBefore() throws {
        let file = try fixture(essay)
        XCTAssertEqual(file.map.chapters.map(\.title), ["The essay", "Footnotes", "What it is missing", "Provenance"])
        let placed = SessionEngine.generatedTextTimeline(file.timeline, using: file.map)
        let starts = Dictionary(uniqueKeysWithValues: placed.chapters.map { ($0.title, $0.startMs) })

        for chapter in file.map.chapters {
            XCTAssertEqual(starts[chapter.title], firstHeardMs(chapter, in: file.timeline), chapter.title)
        }
        let footnotes = try XCTUnwrap(starts["Footnotes"])
        let missing = try XCTUnwrap(starts["What it is missing"])
        let provenance = try XCTUnwrap(starts["Provenance"])
        XCTAssertGreaterThan(missing, footnotes, "What it is missing no longer shares the Footnotes heading's time")
        XCTAssertGreaterThan(provenance, missing, "the chapters keep their order")
    }

    func testPlaybackPastWhatItIsMissingNamesThatChapter() throws {
        let file = try fixture(essay)
        let placed = SessionEngine.generatedTextTimeline(file.timeline, using: file.map)
        let missing = file.chapter("What it is missing")
        let start = try XCTUnwrap(placed.chapters.first { $0.id == missing.id }?.startMs)
        let resolved = MediaTimelineAnchorResolver.resolve(mediaTimeMs: start + 500, timeline: placed)
        XCTAssertEqual(resolved.chapterId, missing.id)
        let beforeIt = MediaTimelineAnchorResolver.resolve(mediaTimeMs: start - 500, timeline: placed)
        XCTAssertEqual(beforeIt.chapterId, file.chapter("Footnotes").id)
    }

    /// The neighbours of the bug, one row each: where a chapter's first character can sit against the file's segments.
    func testPlacementTable() {
        func segment(_ id: String, _ ms: Int, _ chars: Range<Int>) -> MediaTimelineSegment {
            MediaTimelineSegment(id: id, startMs: ms, endMs: ms + 1_000, startChar: chars.lowerBound, endChar: chars.upperBound, text: id)
        }
        let segments = [
            segment("a", 0, 0..<40),
            segment("aside", 1_000, 40..<40),   // a note read where cited: no characters of its own
            segment("b", 2_000, 40..<80),
            segment("c", 3_000, 95..<130),      // 80..<95 is not in the file (a dropped definition, or whitespace)
            segment("d", 4_000, 130..<160),
        ]
        let rows: [(String, Int, String)] = [
            ("at the very start", 0, "a"),
            ("inside a segment", 20, "a"),
            ("at a segment's first character", 95, "c"),
            ("where a note is read, which holds no chapter", 40, "b"),
            ("in text the file leaves out", 85, "c"),
            ("at the first character the file leaves out", 80, "c"),
            ("after everything heard", 200, "d"),
        ]
        for (name, start, expected) in rows {
            XCTAssertEqual(GeneratedTextChapterPlacement.segment(forChapterStart: start, in: segments)?.id, expected, name)
        }
        XCTAssertNil(GeneratedTextChapterPlacement.segment(forChapterStart: 10, in: []))
    }

    func testAnEssayWithBlankLinesKeepsTheSamePlaces() throws {
        // The common shape (a blank line after the notes) placed right before; it must not move.
        let file = try fixture(essay.replacingOccurrences(of: "[^2]: Second note.\n## What it is missing\n",
                                                          with: "[^2]: Second note.\n\n## What it is missing\n\n"))
        let placed = SessionEngine.generatedTextTimeline(file.timeline, using: file.map)
        for chapter in file.map.chapters {
            let old = file.timeline.segments.last { ($0.startChar ?? 0) <= chapter.startChar }?.startMs
            XCTAssertEqual(placed.chapters.first { $0.id == chapter.id }?.startMs, old, chapter.title)
        }
    }

    // MARK: Saved timelines and the engine

    /// The places the old rule saved, for a timeline written before #5524.
    private func savedTheOldWay(_ file: Fixture) -> TranscriptTimeline {
        let chapters = file.map.chapters.compactMap { chapter -> MediaTimelineChapter? in
            guard let segment = file.timeline.segments.last(where: { ($0.startChar ?? 0) <= chapter.startChar }) else { return nil }
            return MediaTimelineChapter(id: chapter.id, title: chapter.title, startMs: segment.startMs, transcriptSegmentId: segment.id)
        }
        return TranscriptTimeline(segments: file.timeline.segments, chapters: chapters, durationMs: file.timeline.durationMs)
    }

    func testTheOldRuleIsTheBugThisGuards() throws {
        let file = try fixture(essay)
        let old = savedTheOldWay(file)
        let footnotes = old.chapters.first { $0.title == "Footnotes" }?.startMs
        XCTAssertEqual(old.chapters.first { $0.title == "What it is missing" }?.startMs, footnotes,
                       "the old rule put What it is missing at the Footnotes heading")
    }

    func testATimelineSavedBeforeTheFixJumpsToTheChapterTapped() throws {
        let file = try fixture(essay)
        let audioFile = FileManager.default.temporaryDirectory.appendingPathComponent("essay-\(UUID().uuidString).m4a")
        try Data("audio".utf8).write(to: audioFile)
        defer { try? FileManager.default.removeItem(at: audioFile) }
        let narration = ItemMedia(sourceType: .generatedTTSPrerendered, url: audioFile.absoluteString,
                                  durationMs: file.timeline.durationMs, nativeMediaId: audioFile.absoluteString)
        let item = Item(id: "item-essay", title: "An essay", mediaType: "text", text: file.text, externalReference: nil,
                        status: "ready", media: narration, transcriptId: "generated-transcript-item-essay")
        let saved = SourceTranscriptTimeline(id: "generated-transcript-item-essay", itemId: item.id,
                                             createdAt: Date(timeIntervalSince1970: 1_760_000_000), timeline: savedTheOldWay(file))
        let repository = InMemorySessionRepository(items: [item.id: item], mapsByItemId: [item.id: file.map],
                                                   transcriptTimelines: [saved.id: saved])
        let audio = RecordingAudioClient(durationMs: file.timeline.durationMs ?? 0)
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: item.id)

        let missing = file.chapter("What it is missing")
        let expected = try XCTUnwrap(firstHeardMs(missing, in: file.timeline))
        let jumped = try engine.jumpToChapter(chapterId: missing.id)

        XCTAssertEqual(jumped.targetType, TargetType.transcriptBackedMedia.rawValue)
        XCTAssertEqual(engine.currentSession?.position.mediaTimeMs, expected, "the first words of What it is missing")
        XCTAssertEqual(engine.currentSession?.position.chapterId, missing.id)
        XCTAssertEqual(audio.mediaPlays.last?.timeMs, expected, "the player is told the same place")

        let provenance = file.chapter("Provenance")
        _ = try engine.jumpToChapter(chapterId: provenance.id)
        XCTAssertEqual(engine.currentSession?.position.mediaTimeMs, firstHeardMs(provenance, in: file.timeline), "the control row")
        XCTAssertEqual(engine.currentSession?.position.chapterId, provenance.id)

        _ = try engine.jumpToChapter(chapterId: missing.id)
        XCTAssertEqual(engine.currentSession?.position.mediaTimeMs, expected, "backwards lands on the same place")

        let stored = try XCTUnwrap(repository.loadTranscriptTimeline(itemId: item.id))
        XCTAssertEqual(stored.timeline.chapters.first { $0.id == missing.id }?.startMs, expected,
                       "the saved timeline is put right, so the rows and next-chapter read it too")
        XCTAssertEqual(stored.timeline.segments, file.timeline.segments, "nothing but the chapter places changes")
    }

    func testOnlyAPreparedArticlesMapChaptersAreRepaired() throws {
        let file = try fixture(essay)
        let saved = SourceTranscriptTimeline(id: "t", itemId: "item-essay", createdAt: Date(), timeline: savedTheOldWay(file))
        let narration = ItemMedia(sourceType: .generatedTTSPrerendered, url: "file:///a.m4a")
        let prepared = Item(id: "item-essay", title: "E", mediaType: "text", text: file.text, externalReference: nil, status: "ready", media: narration)
        XCTAssertNotNil(GeneratedTextChapterPlacement.repaired(saved, item: prepared, map: file.map))

        var podcast = prepared
        podcast.media = ItemMedia(sourceType: .nativeMediaFile, url: "file:///a.mp3")
        XCTAssertNil(GeneratedTextChapterPlacement.repaired(saved, item: podcast, map: file.map), "a podcast's own chapters stay")
        XCTAssertNil(GeneratedTextChapterPlacement.repaired(saved, item: prepared, map: nil))
        var foreign = saved
        foreign.timeline.chapters[0].id = "ch-supertonic-01"
        XCTAssertNil(GeneratedTextChapterPlacement.repaired(foreign, item: prepared, map: file.map), "chapters not from the map stay")
        let right = SourceTranscriptTimeline(id: "t", itemId: "item-essay", createdAt: Date(),
                                             timeline: SessionEngine.generatedTextTimeline(file.timeline, using: file.map))
        XCTAssertNil(GeneratedTextChapterPlacement.repaired(right, item: prepared, map: file.map), "a right timeline is not saved again")
    }

    private func profile() -> RuntimeCapabilityProfile {
        RuntimeCapabilityProfile(id: "phone", displayName: "Phone", capabilities: [
            "sync": ["canonical_persistence"],
            "playback": ["realtime_tts", "prerendered_audio", "native_media"],
            "timeline": ["transcript_segments", "media_time", "chapter_timing"],
        ])
    }
}

/// Records the media starts the engine asks for.
private final class RecordingAudioClient: AudioPlaybackClient {
    let durationMs: Int
    var mediaPlays: [(targetId: String, timeMs: Int)] = []
    private var mediaTimeMs: Int?

    init(durationMs: Int) { self.durationMs = durationMs }

    func prepareSpeechText(_ text: String) throws -> String { SpeechTextNormalizer.normalize(text) }
    func play(targetId: String) throws {}
    func play(targetId: String, fromMediaTimeMs mediaTimeMs: Int) throws {
        self.mediaTimeMs = mediaTimeMs
        mediaPlays.append((targetId, mediaTimeMs))
    }
    func pause() throws {}
    func stop() throws {}
    func currentCharOffset() -> Int? { nil }
    func currentRecoveryCharOffset() -> Int? { nil }
    func currentMediaTimeMs() -> Int? { mediaTimeMs }
    func currentPlaybackDurationMs() -> Int? { durationMs }
    func currentPlaybackPosition() -> PlaybackPosition? { nil }
    func isPlaybackComplete(targetId: String) -> Bool { false }
    func playbackStartStatus(targetId: String) -> PlaybackStartStatus { .confirmed }
    func isAwaitingRenderedAudio(targetId: String) -> Bool { false }
    func playbackTransportState(targetId: String) -> PlaybackTransportState? { nil }
    func setRemoteCommandHandlingEnabled(_ enabled: Bool) {}
}
