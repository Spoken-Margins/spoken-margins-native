import Foundation
import XCTest
@testable import SessionKit

/// #866: a shared Margin on an article, or a Margin recorded in its text, has a text place. An article played
/// from prepared narration plays as media, and `seekText` refused it, so Add Margin recorded at the old
/// source position instead of at the Margin. The narration timeline says where in the audio a text place is.
final class PreparedNarrationTextSeekTests: XCTestCase {
    private let text = "First sentence. Second sentence. Third sentence."
    private let timeline = TranscriptTimeline(segments: [
        MediaTimelineSegment(id: "1", startMs: 0, endMs: 1_000, startChar: 0, endChar: 15, text: "First sentence."),
        MediaTimelineSegment(id: "2", startMs: 1_000, endMs: 2_000, startChar: 16, endChar: 32, text: "Second sentence."),
        MediaTimelineSegment(id: "3", startMs: 2_000, endMs: 3_000, startChar: 33, endChar: 48, text: "Third sentence.")
    ], chapters: [], durationMs: 3_000)

    func testATextPlaceMapsToTheNarrationTimeAndNeverPastTheRenderedAudio() {
        func ms(_ offset: Int, _ timeline: TranscriptTimeline? = nil) -> Int? {
            PreparedNarrationFallback.mediaTimeMs(textOffset: offset, timeline: timeline ?? self.timeline)
        }
        XCTAssertEqual(ms(0), 0, "the first character")
        XCTAssertEqual(ms(24), 1_500, "halfway through the second sentence")
        XCTAssertEqual(ms(16), 1_000, "exactly at a sentence start")
        XCTAssertEqual(ms(15), 1_000, "the space between two sentences maps to the next one's start")
        XCTAssertEqual(ms(47), 2_933, "the last character of the last sentence")
        XCTAssertNil(ms(48), "the audio ends before text that isn't rendered")
        let partial = TranscriptTimeline(segments: Array(timeline.segments.prefix(2)), chapters: [], durationMs: 2_000)
        XCTAssertEqual(ms(20, partial), 1_250)
        XCTAssertNil(ms(40, partial), "a starter render doesn't reach the third sentence")
        XCTAssertNil(ms(5, TranscriptTimeline(segments: [], chapters: [], durationMs: nil)), "no timeline, no place")
        let unplaced = TranscriptTimeline(segments: [
            MediaTimelineSegment(id: "x", startMs: 0, endMs: 1_000, text: "No text positions")
        ], chapters: [], durationMs: 1_000)
        XCTAssertNil(ms(5, unplaced), "segments without text positions can't place text")
    }

    func testSeekTextMovesPreparedNarrationToThatPlaceInTheAudio() throws {
        let (engine, audio) = try narrationEngine()
        let sought = try engine.seekText(toCharOffset: 24)
        XCTAssertEqual(audio.seeks, [1_500], "the narration moves to the Margin's sentence, not the old position")
        XCTAssertEqual(sought.currentMediaTimeMs, 1_500)
        XCTAssertEqual(sought.currentTextStart, 24, "the new Margin's text anchor reads the moved position")
        XCTAssertEqual(sought.status, .playing, "a seek keeps the transport state")
    }

    func testSeekTextRefusesAPlaceTheNarrationDoesntReach() throws {
        let (engine, audio) = try narrationEngine(renderedSegments: 2)
        XCTAssertThrowsError(try engine.seekText(toCharOffset: 40)) { error in
            XCTAssertEqual(error as? SessionKitError, .invalidCommandForState("seekText"))
        }
        XCTAssertEqual(audio.seeks, [], "nothing moved, so the caller can tell and not record at the wrong place")
    }

    /// A restored, paused session has no player until it plays: the move is staged, as a media seek is.
    func testSeekTextOnARestoredPausedNarrationStagesThePlace() throws {
        let (engine, audio) = try narrationEngine(playing: false, hasPlayer: false)
        let staged = try engine.seekText(toCharOffset: 24)
        XCTAssertEqual(staged.status, .paused)
        XCTAssertEqual(staged.currentMediaTimeMs, 1_500, "the next start opens the narration at the Margin")
        XCTAssertEqual(staged.currentTextStart, 24)
        XCTAssertEqual(audio.seeks, [], "no player to move")
    }

    /// #1537: a Margin recorded while the article was read with on-device speech has only a text place. Once the
    /// article is prepared, its Margins play from the narration, and "Play this moment" refused the Margin
    /// (`invalid_command_for_state:playInterjectionAnchor`) because the anchor had no media time.
    func testATextOnlyMarginOnPreparedNarrationOpensAtItsPassage() throws {
        let (engine, audio) = try narrationEngine()
        let margin = try textOnlyMargin(in: engine, startChar: 24)

        let played = try engine.playInterjectionAnchor(margin)

        XCTAssertEqual(played.targetType, TargetType.transcriptBackedMedia.rawValue, "the prepared narration plays the Margin")
        XCTAssertEqual(played.currentMediaTimeMs, 1_500, "at the Margin's sentence in the narration")
        XCTAssertEqual(audio.mediaTimeMs, 1_500, "the player opens there")
        XCTAssertEqual(played.currentTextStart, 24)
    }

    /// A partly rendered narration doesn't reach every Margin. That Margin is read with on-device speech from its
    /// place, as a Margin a publisher recording doesn't reach is (#547), instead of refusing to play.
    func testATextOnlyMarginPastAPartialRenderIsReadWithOnDeviceSpeech() throws {
        let (engine, audio) = try narrationEngine(renderedSegments: 2)
        let margin = try textOnlyMargin(in: engine, startChar: 40)

        let played = try engine.playInterjectionAnchor(margin)

        XCTAssertEqual(played.targetType, TargetType.itemTextTTS.rawValue)
        XCTAssertEqual(engine.currentSession?.position.charOffset, 40)
        XCTAssertEqual(audio.activeTargetId, "article", "on-device speech of the article starts")
        XCTAssertEqual(audio.spokenFromCharOffset, 40, "from the Margin's place")
    }

    /// A Margin recorded while the narration played keeps its own media time; nothing changes for it.
    func testAMarginWithAMediaTimeStillOpensAtThatTime() throws {
        let (engine, audio) = try narrationEngine()
        let margin = try textOnlyMargin(in: engine, startChar: 24, mediaTimeMs: 2_400)

        let played = try engine.playInterjectionAnchor(margin)

        XCTAssertEqual(played.currentMediaTimeMs, 2_400)
        XCTAssertEqual(audio.mediaTimeMs, 2_400)
    }

    /// #1577: "Play this moment" on a spoken Margin with only a text place, as the app wires it: the engine opens the
    /// Margin's place, the moment picks its clock from what is playing, leads in thirty seconds of narration before
    /// the Margin (here, from the start of the article), and reads the same place back from the engine.
    func testPlayThisMomentOnATextOnlyMarginReadAloudCountsDownOnTheNarrationClock() throws {
        let (engine, audio) = try narrationEngine(renderedSegments: 2)
        let margin = try textOnlyMargin(in: engine, startChar: 40, audioPath: "interjections/margin.m4a")
        XCTAssertFalse(margin.isInlineSpokenMargin, "no media time: the early return behind #1577")
        let played = try engine.playInterjectionAnchor(margin)
        XCTAssertEqual(played.targetType, TargetType.itemTextTTS.rawValue)
        XCTAssertNil(played.currentMediaTimeMs, "on-device speech has no media clock")
        XCTAssertEqual(played.currentTextStart, 40)

        let clock: MarginMomentClock = played.targetType == TargetType.itemTextTTS.rawValue ? .liveNarration : .media
        let anchors = try XCTUnwrap(MarginMomentPlanner.anchors(
            played: margin, among: [margin], clock: clock, targetMediaTimeMs: played.currentMediaTimeMs))
        let sequence = MarginMomentSequence(
            itemId: "article", target: anchors.target, otherMargins: anchors.others, tickAdvanceLimitMs: clock.tickAdvanceLimitMs)
        XCTAssertEqual(anchors.target.mediaTimeMs, 2_857, "40 characters at 14 a second")
        XCTAssertEqual(sequence.startMediaTimeMs, 0, "thirty seconds before 2.9 s is the start")

        // The lead-in goes to the start of the article: the engine reads there, and the card counts down from it.
        let start = MarginMomentClock.sentenceStart(atOrAfter: clock.textOffset(forPosition: sequence.startMediaTimeMs), before: 40, in: text)
        let led = try engine.seekText(toCharOffset: start)
        XCTAssertEqual(audio.spokenFromCharOffset, 0)
        XCTAssertEqual(led.currentTextStart, 0)
        let position = led.currentTextStart.map(clock.position(forTextOffset:))
        XCTAssertEqual(sequence.targetCountdown(currentMediaTimeMs: position), "0:03")
    }

    /// The same Margin once the article is prepared: the moment counts on the narration's own media time, which the
    /// engine found from the text place, so the Margin plays in the narration (#1537) and not in speech.
    func testPlayThisMomentOnATextOnlyMarginOnPreparedNarrationCountsOnMediaTime() throws {
        let (engine, audio) = try narrationEngine()
        let margin = try textOnlyMargin(in: engine, startChar: 24, audioPath: "interjections/margin.m4a")
        let played = try engine.playInterjectionAnchor(margin)
        XCTAssertEqual(played.targetType, TargetType.transcriptBackedMedia.rawValue)

        let clock: MarginMomentClock = played.targetType == TargetType.itemTextTTS.rawValue ? .liveNarration : .media
        let anchors = try XCTUnwrap(MarginMomentPlanner.anchors(
            played: margin, among: [margin], clock: clock, targetMediaTimeMs: played.currentMediaTimeMs))
        let sequence = MarginMomentSequence(
            itemId: "article", target: anchors.target, otherMargins: anchors.others, tickAdvanceLimitMs: clock.tickAdvanceLimitMs)
        XCTAssertEqual(anchors.target.mediaTimeMs, 1_500)
        XCTAssertEqual(sequence.startMediaTimeMs, 0)

        let led = try engine.seekMedia(toMediaTimeMs: sequence.startMediaTimeMs)
        XCTAssertEqual(audio.seeks.last, 0)
        XCTAssertEqual(sequence.targetCountdown(currentMediaTimeMs: led.currentMediaTimeMs), "0:02", "1.5 s to go, rounded up")
    }

    private func textOnlyMargin(
        in engine: SessionEngine, startChar: Int, mediaTimeMs: Int? = nil, audioPath: String? = nil
    ) throws -> Interjection {
        var anchor = Anchor(anchorType: .text, startChar: startChar, endChar: startChar + 4, anchorBefore: "", anchorAfter: "")
        anchor.mediaTimeMs = mediaTimeMs
        let margin = Interjection(
            id: "margin", itemId: "article", sessionId: try XCTUnwrap(engine.currentSession?.id), targetType: .item,
            targetId: "article", createdAt: Date(timeIntervalSince1970: 2), roughPercent: 50, anchor: anchor,
            audioPath: audioPath, audioStatus: audioPath == nil ? "none" : "recorded", transcriptionStatus: "complete",
            transcript: nil, cleanedTranscript: nil, displayText: "A note", status: "active")
        try XCTUnwrap(store).saveInterjection(margin)
        return margin
    }

    // MARK: - Fixture

    /// The repository behind the last `narrationEngine()`.
    private var store: InMemorySessionRepository?

    /// #6459: views ask the session's clock for a friend's Margin on the main thread as they draw, so it is answered from
    /// the item and timeline the engine already holds, never from storage. A playing narration's map is the one
    /// `seekText` uses, held from the first publish, and a restored session has it before anything plays.
    func testTheSharedMarginClockOnNarrationIsHeldAndReadsNoStorage() throws {
        for playing in [true, false] {
            let (engine, _) = try narrationEngine(playing: playing, hasPlayer: playing, counting: true)
            let repository = try XCTUnwrap(store as? StorageReadCountingRepository)
            repository.reads = 0
            guard case .narration(let map)? = engine.sharedMarginClock(itemId: "article") else {
                return XCTFail("playing \(playing): a narrated article places a friend's Margin on its narration")
            }
            XCTAssertEqual(map.mediaTimeMs(textOffset: 24), 1_500, "the passage's time, as seekText finds it")
            XCTAssertNil(map.mediaTimeMs(textOffset: 48), "past the render, no place")
            XCTAssertNil(engine.sharedMarginClock(itemId: "another"), "another item has no clock in this session")
            XCTAssertEqual(repository.reads, 0, "playing \(playing): no storage read on the drawing path")
        }
    }

    /// Audit on 476eeb7, finding 1: on a partly rendered *prepared* narration, a friend's exact-edition Margin past the
    /// render must not be sent to the passage route, because `seekText` refuses that place there (the friend's voice then
    /// played wherever the narration was). Its tap keeps the moment at the sender's time, as before #6459.
    func testATapOnAMarginPastAPreparedRenderNeverGoesToTheRefusedPassage() throws {
        let (engine, audio) = try narrationEngine(renderedSegments: 2)
        let clock = engine.sharedMarginClock(itemId: "article")
        guard case .narration(let map)? = clock else { return XCTFail("a narrated article places Margins on its narration") }
        XCTAssertFalse(map.readsOnPastItsEnd, "a prepared narration has no on-device reading past its render")
        var layer = ImportedCommentaryLayer(
            id: "layer", itemId: "article", packageDigest: String(repeating: "a", count: 64), packageId: "p",
            itemIdentity: SharedItemIdentity(itemType: .text, title: "Article"), displayLabel: "Sam",
            importedAt: Date(timeIntervalSince1970: 1))
        layer.isEnabled = true
        func margin(_ evidence: AnchorResolutionEvidenceClass) -> ImportedCommentaryInterjection {
            ImportedCommentaryInterjection(
                id: "m", layerId: "layer", packageScopedId: "m", createdAt: Date(timeIntervalSince1970: 1),
                anchorEvidence: PortableAnchorEvidence(anchorType: .media, startChar: nil, mediaTimeMs: 2_500),
                approvedTranscript: "words", audioPath: "m.m4a",
                resolution: ImportedAnchorResolution(evidenceClass: evidence, localStartChar: 40))
        }
        for evidence in [AnchorResolutionEvidenceClass.exactEdition, .recipientConfirmed, .articleTextVerified] {
            XCTAssertFalse(
                SharedMarginMomentPlace.goesToPassage(margin(evidence), in: layer, sessionClock: clock),
                "\(evidence): the passage route would only throw here")
        }
        XCTAssertEqual(
            SharedMarginMomentPlace.position(margin(.exactEdition), sessionClock: clock),
            .init(mediaTimeMs: 2_500, isApproximate: true),
            "the moment plays at the sender's time, marked approximate, as on main")
        // The passage route's seek is what refused: the reason this route must not be taken.
        XCTAssertThrowsError(try engine.seekText(toCharOffset: 40))
        XCTAssertEqual(audio.seeks, [])
    }

    private func narrationEngine(
        renderedSegments: Int = 3, playing: Bool = true, hasPlayer: Bool = true, counting: Bool = false
    ) throws -> (SessionEngine, NarrationAudioClient) {
        let file = FileManager.default.temporaryDirectory.appending(path: "narration-\(UUID().uuidString).m4a")
        try Data("narration".utf8).write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        let item = Item(
            id: "article", title: "Article", mediaType: "text", text: text, externalReference: nil, status: "ready",
            media: ItemMedia(sourceType: .generatedTTSPrerendered, url: file.absoluteString, durationMs: 3_000, nativeMediaId: file.absoluteString)
        )
        let session = Session(
            id: "session", itemId: item.id, status: "in_progress", phase: .itemPlayback,
            currentTargetType: .transcriptBackedMedia, currentTargetId: file.absoluteString,
            position: Position(charOffset: 33, mediaTimeMs: 2_000), completionPercent: 66, playbackRate: 1
        )
        let repository = counting
            ? StorageReadCountingRepository(items: [item.id: item], sessions: [session.id: session])
            : InMemorySessionRepository(items: [item.id: item], sessions: [session.id: session])
        store = repository
        try repository.saveTranscriptTimeline(SourceTranscriptTimeline(
            id: "timeline", itemId: item.id, createdAt: Date(timeIntervalSince1970: 1),
            timeline: TranscriptTimeline(segments: Array(timeline.segments.prefix(renderedSegments)), chapters: [], durationMs: 3_000)
        ))
        let audio = NarrationAudioClient()
        audio.hasPlayer = hasPlayer
        let engine = SessionEngine(
            profile: RuntimeCapabilityProfile(
                id: "phone", displayName: "Phone",
                capabilities: ["sync": ["canonical_persistence"], "playback": ["prerendered_audio", "native_media"]]
            ),
            repository: repository, audio: audio
        )
        _ = try engine.inspectSession(sessionId: session.id)
        XCTAssertEqual(engine.currentSession?.currentTargetType, .transcriptBackedMedia, "the narration file is there, so it plays")
        if playing {
            _ = try engine.resumePlayback()
            XCTAssertEqual(try engine.syncPlaybackProgress().status, .playing)
        }
        return (engine, audio)
    }
}

/// A media player that plays the narration file and records where it was moved.
private final class NarrationAudioClient: AudioPlaybackClient {
    var activeTargetId: String?
    var mediaTimeMs: Int?
    var seeks: [Int] = []
    /// A session restored at launch has no player until it plays, as AVPlayerStreamPlaybackClient reports it.
    var hasPlayer = true

    func requestMediaSeek(toMediaTimeMs mediaTimeMs: Int) throws -> MediaSeekRequest {
        guard hasPlayer else { throw SessionKitError.invalidCommandForState("media_seek_player_unavailable") }
        try seek(toMediaTimeMs: mediaTimeMs)
        return MediaSeekRequest(id: 0, targetId: activeTargetId, requestedMediaTimeMs: mediaTimeMs)
    }

    func prepareSpeechText(_ text: String) throws -> String { text }
    /// Where on-device speech of the text was started, for a place the narration doesn't reach.
    var spokenFromCharOffset: Int?

    func play(targetId: String) throws { activeTargetId = targetId }
    func play(targetId: String, from charOffset: Int) throws {
        activeTargetId = targetId
        spokenFromCharOffset = charOffset
    }
    func play(targetId: String, fromMediaTimeMs mediaTimeMs: Int) throws {
        activeTargetId = targetId
        self.mediaTimeMs = mediaTimeMs
    }
    func seek(toMediaTimeMs mediaTimeMs: Int) throws {
        self.mediaTimeMs = mediaTimeMs
        seeks.append(mediaTimeMs)
    }
    func setPlaybackRate(_ rate: Double) throws {}
    func setMixesWithOtherAudio(_ enabled: Bool) throws {}
    func pause() throws {}
    func currentPlaybackPosition() -> PlaybackPosition? {
        mediaTimeMs.map {
            PlaybackPosition(targetId: activeTargetId, mediaTimeMs: $0, durationMs: 3_000, playbackRate: 1, anchorConfidence: .mediaTime)
        }
    }
}

/// Counts the item and timeline reads a view's draw must not make (#6459).
private final class StorageReadCountingRepository: InMemorySessionRepository, @unchecked Sendable {
    var reads = 0

    override func loadItem(id: String) throws -> Item {
        reads += 1
        return try super.loadItem(id: id)
    }

    override func loadTranscriptTimeline(itemId: String) throws -> SourceTranscriptTimeline? {
        reads += 1
        return try super.loadTranscriptTimeline(itemId: itemId)
    }

    override func transcriptTimelineStamp(itemId: String) throws -> String? {
        reads += 1
        return try super.transcriptTimelineStamp(itemId: itemId)
    }
}
