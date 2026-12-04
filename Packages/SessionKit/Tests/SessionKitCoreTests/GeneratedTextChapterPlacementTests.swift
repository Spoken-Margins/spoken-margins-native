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

    /// Since #5530 the import keeps a blank line between a note and a heading right under it, so a new import no longer
    /// has the bug's shape. Articles already in a Library keep the text stored before, which these tests guard: when
    /// the Markdown has the shape, the fixture takes the stored text back to it (the blank line out, the chapters after
    /// it one character earlier).
    private func fixture(_ markdown: String) throws -> Fixture {
        let parsed = try ObsidianMarkdownParser.parse(fileName: "essay.md", contents: markdown)
        var text = parsed.text
        var map = try XCTUnwrap(parsed.deterministicListeningMap(itemId: "item-essay"))
        if markdown.contains("[^2]: Second note.\n## What it is missing") {
            let added = try XCTUnwrap(text.range(of: "Second note.\n\nWhat it is missing"), "the import keeps the blank line")
            let blank = text.distance(from: text.startIndex, to: added.lowerBound) + "Second note.\n".count
            text.remove(at: text.index(text.startIndex, offsetBy: blank))
            for index in map.chapters.indices {
                if map.chapters[index].startChar > blank { map.chapters[index].startChar -= 1 }
                if map.chapters[index].endChar > blank { map.chapters[index].endChar -= 1 }
            }
            XCTAssertTrue(text.contains("Second note.\nWhat it is missing"))
        }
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
        let placed = SessionEngine.generatedTextTimeline(file.timeline, using: file.map, text: file.text)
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
        let placed = SessionEngine.generatedTextTimeline(file.timeline, using: file.map, text: file.text)
        let missing = file.chapter("What it is missing")
        let start = try XCTUnwrap(placed.chapters.first { $0.id == missing.id }?.startMs)
        let resolved = MediaTimelineAnchorResolver.resolve(mediaTimeMs: start + 500, timeline: placed)
        XCTAssertEqual(resolved.chapterId, missing.id)
        let beforeIt = MediaTimelineAnchorResolver.resolve(mediaTimeMs: start - 500, timeline: placed)
        XCTAssertEqual(beforeIt.chapterId, file.chapter("Footnotes").id)
    }

    /// The Test Desk's proof essay (#5524 on 274274d): no blank line after a heading, so the second paragraph of "What it
    /// is missing" and all of "Provenance" are one chunk. Both chapters were given that segment's start: the Provenance
    /// row landed on the words before it, and playback named Provenance over What it is missing and never named it.
    private let proofEssay = """
    # An essay
    ## The essay
    The body says a thing.[^1] And another thing.[^2] It goes on for a while, long enough to be a paragraph of its own.
    ## Footnotes
    [^1]: First note.
    [^2]: Second note.
    ## What it is missing
    The missing part is here. It is long enough to be its own paragraph and to be heard clearly.

    It has a second paragraph too, long enough that the narrator reads it as a piece of its own.

    ## Provenance
    Where it came from, who wrote it down first, and how it reached this page.
    """

    func testAChapterThatStartsInsideASegmentGetsItsOwnTimeAndName() throws {
        let file = try fixture(proofEssay)
        let missing = file.chapter("What it is missing")
        let provenance = file.chapter("Provenance")
        let shared = try XCTUnwrap(file.timeline.segments.first { segment in
            guard let lower = segment.startChar, let upper = segment.endChar else { return false }
            return lower < provenance.startChar && provenance.startChar < upper
        }, "the essay still has the shape of the bug: Provenance's heading inside a segment")
        XCTAssertEqual(firstHeardMs(missing, in: file.timeline), shared.startMs, "and What it is missing first heard there")

        let placed = SessionEngine.generatedTextTimeline(file.timeline, using: file.map, text: file.text)
        let starts = placed.chapters.map(\.startMs)
        XCTAssertEqual(starts, starts.sorted(), "chapters stay in order")
        XCTAssertEqual(Set(starts).count, starts.count, "no two chapters share a time")
        let missingStart = try XCTUnwrap(placed.chapters.first { $0.id == missing.id }?.startMs)
        let provenanceStart = try XCTUnwrap(placed.chapters.first { $0.id == provenance.id }?.startMs)
        XCTAssertEqual(missingStart, shared.startMs)
        XCTAssertGreaterThan(provenanceStart, missingStart)
        XCTAssertLessThan(provenanceStart, shared.endMs)

        // Playing through: What it is missing is named while its words play, then Provenance.
        XCTAssertEqual(MediaTimelineAnchorResolver.resolve(mediaTimeMs: missingStart + 1, timeline: placed).chapterId, missing.id)
        XCTAssertEqual(MediaTimelineAnchorResolver.resolve(mediaTimeMs: provenanceStart - 1, timeline: placed).chapterId, missing.id)
        XCTAssertEqual(MediaTimelineAnchorResolver.resolve(mediaTimeMs: provenanceStart, timeline: placed).chapterId, provenance.id)
    }

    func testRowTapsInTheProofEssayLandApartAndAreNamedRight() throws {
        let file = try fixture(proofEssay)
        let (engine, audio, repository, item) = try preparedEngine(file, saved: savedTheOldWay(file))
        let missing = file.chapter("What it is missing")
        let provenance = file.chapter("Provenance")

        _ = try engine.jumpToChapter(chapterId: missing.id)
        let missingLanding = try XCTUnwrap(engine.currentSession?.position.mediaTimeMs)
        XCTAssertEqual(missingLanding, firstHeardMs(missing, in: file.timeline))
        XCTAssertEqual(engine.currentSession?.position.chapterId, missing.id, "the dock names What it is missing")

        _ = try engine.jumpToChapter(chapterId: provenance.id)
        let provenanceLanding = try XCTUnwrap(engine.currentSession?.position.mediaTimeMs)
        XCTAssertGreaterThan(provenanceLanding, missingLanding, "Provenance no longer lands on What it is missing's words")
        XCTAssertEqual(engine.currentSession?.position.chapterId, provenance.id)
        XCTAssertEqual(audio.mediaPlays.last?.timeMs, provenanceLanding)

        _ = try engine.jumpToChapter(chapterId: missing.id)
        XCTAssertEqual(engine.currentSession?.position.mediaTimeMs, missingLanding, "backwards lands on the same place")
        XCTAssertEqual(engine.currentSession?.position.chapterId, missing.id)

        let stored = try XCTUnwrap(repository.loadTranscriptTimeline(itemId: item.id))
        XCTAssertEqual(stored.timeline.chapters.first { $0.id == provenance.id }?.startMs, provenanceLanding,
                       "a timeline saved by the first fix (or before it) is placed again and saved")
    }

    func testStartWithinASegmentTable() {
        let segment = MediaTimelineSegment(id: "s", startMs: 10_000, endMs: 20_000, startChar: 100, endChar: 200, text: "s")
        let words = Array(String(repeating: "w", count: 300))
        // The segment starts at a line break and two spaces before its words, as one before a heading does.
        let leading = Array(String(repeating: "w", count: 100) + "\n  " + String(repeating: "w", count: 197))
        XCTAssertEqual(GeneratedTextChapterPlacement.startMs(forChapterStart: 103, in: segment, text: leading), 10_000,
                       "only whitespace before the chapter: the segment's start")
        XCTAssertEqual(GeneratedTextChapterPlacement.startMs(forChapterStart: 150, in: segment, text: leading), 15_000)
        XCTAssertEqual(GeneratedTextChapterPlacement.startMs(forChapterStart: 150, in: segment, text: []), 10_000,
                       "no text to read: the segment's start, as before")
        let rows: [(String, Int, Int)] = [
            ("at the segment's first character", 100, 10_000),
            ("a quarter in", 125, 12_500),
            ("half way", 150, 15_000),
            ("at the last character", 199, 19_900),
            ("before the segment (a chapter first heard here)", 80, 10_000),
            ("at its end (not inside)", 200, 10_000),
        ]
        for (name, start, expected) in rows {
            XCTAssertEqual(GeneratedTextChapterPlacement.startMs(forChapterStart: start, in: segment, text: words), expected, name)
        }
        let instant = MediaTimelineSegment(id: "i", startMs: 5_000, endMs: 5_000, startChar: 0, endChar: 10, text: "i")
        XCTAssertEqual(GeneratedTextChapterPlacement.startMs(forChapterStart: 5, in: instant, text: words), 5_000, "no time to share")
        let aside = MediaTimelineSegment(id: "a", startMs: 0, endMs: 1_000, startChar: 40, endChar: 40, text: "Note 1.")
        XCTAssertEqual(GeneratedTextChapterPlacement.startMs(forChapterStart: 40, in: aside, text: words), 0, "a note has no characters")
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
        let placed = SessionEngine.generatedTextTimeline(file.timeline, using: file.map, text: file.text)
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
        let (engine, audio, repository, item) = try preparedEngine(file, saved: savedTheOldWay(file))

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
                                             timeline: SessionEngine.generatedTextTimeline(file.timeline, using: file.map, text: file.text))
        XCTAssertNil(GeneratedTextChapterPlacement.repaired(right, item: prepared, map: file.map), "a right timeline is not saved again")
    }

    /// An engine playing `file` as a prepared article whose saved timeline is `saved`.
    private func preparedEngine(_ file: Fixture, saved timeline: TranscriptTimeline) throws
        -> (SessionEngine, RecordingAudioClient, InMemorySessionRepository, Item) {
        let audioFile = FileManager.default.temporaryDirectory.appendingPathComponent("essay-\(UUID().uuidString).m4a")
        try Data("audio".utf8).write(to: audioFile)
        addTeardownBlock { try? FileManager.default.removeItem(at: audioFile) }
        let narration = ItemMedia(sourceType: .generatedTTSPrerendered, url: audioFile.absoluteString,
                                  durationMs: file.timeline.durationMs, nativeMediaId: audioFile.absoluteString)
        let item = Item(id: "item-essay", title: "An essay", mediaType: "text", text: file.text, externalReference: nil,
                        status: "ready", media: narration, transcriptId: "generated-transcript-item-essay")
        let saved = SourceTranscriptTimeline(id: "generated-transcript-item-essay", itemId: item.id,
                                             createdAt: Date(timeIntervalSince1970: 1_760_000_000), timeline: timeline)
        let repository = InMemorySessionRepository(items: [item.id: item], mapsByItemId: [item.id: file.map],
                                                   transcriptTimelines: [saved.id: saved])
        let audio = RecordingAudioClient(durationMs: file.timeline.durationMs ?? 0)
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: item.id)
        return (engine, audio, repository, item)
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
