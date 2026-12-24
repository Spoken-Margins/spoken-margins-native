import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitPersistence

/// #547 (slice 3 of #239): an article with its publisher's recording and a text-to-time map plays the
/// recording, anchors Margins to the article's words through the map, and reads the text with on-device
/// speech from the same place when the recording can't play. The article stays a plain article in the
/// Library, so Build 29 opens it and resumes it as an article.
final class PublisherAudioPlaybackTests: XCTestCase {
    private let recordingURL = "https://publisher.example/post/voiceover.mp3"
    private let sentences = [
        "The harbour shelters fishing boats.",
        "Gulls circle the old pier at dawn.",
        "Night fog rolls in from the sea."
    ]

    private var text: String { sentences.joined(separator: " ") }

    private func article(media: ItemMedia? = nil, mediaType: String = "text") -> Item {
        Item(id: "item-post", title: "A harbour", mediaType: mediaType, text: text,
             externalReference: "https://example.com/harbour", status: "ready", media: media)
    }

    /// The voiceover opens with a 1 s intro; each sentence then takes 3 s with a 1 s pause after it.
    private func map() -> TranscriptTimeline {
        var segments: [MediaTimelineSegment] = []
        var cursor = 0
        for (index, sentence) in sentences.enumerated() {
            let startMs = 1_000 + index * 4_000
            segments.append(MediaTimelineSegment(
                id: "publisher-audio-\(index + 1)", startMs: startMs, endMs: startMs + 3_000,
                startChar: cursor, endChar: cursor + sentence.count, text: sentence))
            cursor += sentence.count + 1
        }
        return TranscriptTimeline(segments: segments, chapters: [], durationMs: 13_000)
    }

    private func record(map: TranscriptTimeline?, status: String? = "aligned(3 of 3 sentences)", url: String? = nil) -> PublisherAudio {
        PublisherAudio(itemId: "item-post", audioURL: url ?? recordingURL, durationMs: 13_000,
                       detectedFrom: "feed_enclosure", textMap: map, textMapStatus: status)
    }

    private func profile() -> RuntimeCapabilityProfile {
        RuntimeCapabilityProfile(
            id: "phone", displayName: "Phone",
            capabilities: [
                "sync": ["canonical_persistence"],
                "playback": ["realtime_tts", "prerendered_audio", "native_media"],
                "timeline": ["transcript_segments", "media_time", "chapter_timing"],
                "interjection": ["record_audio"]
            ]
        )
    }

    private func repository(map: TranscriptTimeline?, status: String? = "aligned(3 of 3 sentences)", item: Item? = nil) -> InMemorySessionRepository {
        let item = item ?? article()
        let repository = InMemorySessionRepository(items: [item.id: item])
        repository.publisherAudio[item.id] = record(map: map, status: status)
        return repository
    }

    // MARK: The rules

    func testOnlyAnArticleWithAUsableMapAndAddressPlaysItsRecording() {
        XCTAssertNotNil(PublisherAudioPlayback.plan(for: article(), record: record(map: map())))
        let plain = article()
        let cases: [(String, Item, PublisherAudio?)] = [
            ("no record", plain, nil),
            ("no map yet", plain, record(map: nil, status: nil)),
            ("map not kept", plain, record(map: nil, status: "no_match(1 of 3 sentences)")),
            ("empty map", plain, record(map: TranscriptTimeline(segments: [], chapters: [], durationMs: 0))),
            ("map without text places", plain, record(map: TranscriptTimeline(
                segments: [MediaTimelineSegment(id: "a", startMs: 0, endMs: 1_000, text: "x")], chapters: [], durationMs: 1_000))),
            ("a file address", plain, record(map: map(), url: "file:///private/var/voiceover.mp3")),
            ("no address", plain, record(map: map(), url: "not a url")),
            ("another scheme", plain, record(map: map(), url: "ftp://publisher.example/voiceover.mp3")),
            ("a record of another item", plain, { var other = record(map: map()); other.itemId = "item-other"; return other }()),
            ("an audiobook", article(mediaType: "audiobook"), record(map: map())),
            ("a podcast episode", article(mediaType: TargetType.transcriptBackedMedia.rawValue), record(map: map())),
            ("an imported recording", article(media: ItemMedia(sourceType: .nativeMediaFile, url: "file:///a.m4a")), record(map: map())),
            ("a streamed episode", article(media: ItemMedia(sourceType: .remoteStream, url: "https://x.example/a.mp3")), record(map: map())),
            ("a browser-owned player", article(media: ItemMedia(sourceType: .browserOwnedMedia, url: "https://x.example/p")), record(map: map())),
            ("no text", { var empty = article(); empty.text = " \n"; return empty }(), record(map: map())),
            ("a deleted article", { var gone = article(); gone.deletedAt = Date(timeIntervalSince1970: 1); return gone }(), record(map: map()))
        ]
        for (name, item, record) in cases {
            XCTAssertNil(PublisherAudioPlayback.plan(for: item, record: record), name)
            XCTAssertFalse(PublisherAudioPlayback.playsRecording(summary: LibraryItemSummary(item), record: record),
                           "the summary check refuses it too: \(name)")
        }
        for media in [ItemMedia(sourceType: .generatedTTSRealtime), ItemMedia(sourceType: .generatedTTSPrerendered, url: "file:///tmp/n.caf")] {
            XCTAssertNotNil(PublisherAudioPlayback.plan(for: article(media: media), record: record(map: map())),
                            "generated narration gives way to the publisher's own recording: \(media.sourceType)")
            XCTAssertTrue(PublisherAudioPlayback.playsRecording(summary: LibraryItemSummary(article(media: media)), record: record(map: map())))
        }
        XCTAssertTrue(PublisherAudioPlayback.playsRecording(summary: LibraryItemSummary(article()), record: record(map: map())),
                      "the play-start check reads a summary, with no article text, and gives the plan's answer (#2506)")
    }

    func testThePlayingCopyHasTheRecordingAndTheStoredCopyGetsItsOwnAudioBack() throws {
        let narration = ItemMedia(sourceType: .generatedTTSPrerendered, url: "file:///tmp/n.caf", nativeMediaId: "file:///tmp/n.caf")
        for original in [nil, narration] as [ItemMedia?] {
            let item = article(media: original)
            let plan = try XCTUnwrap(PublisherAudioPlayback.plan(for: item, record: record(map: map())))
            let playing = plan.playing(item)
            XCTAssertEqual(playing.media?.sourceType, .remoteStream)
            XCTAssertEqual(playing.media?.url, recordingURL)
            XCTAssertEqual(playing.media?.durationMs, 13_000)
            XCTAssertEqual(plan.playing(playing), playing, "playing twice changes nothing")
            XCTAssertEqual(plan.stored(playing), item, "what is saved is the article as it was")
            XCTAssertEqual(plan.stored(item), item, "an item that never had the recording is untouched")
        }
    }

    func testAStoredArticleSessionPlaysAtTheTimeTheMapGivesAndIsStoredBackAsTheArticle() throws {
        let plan = try XCTUnwrap(PublisherAudioPlayback.plan(for: article(), record: record(map: map())))
        let secondStart = sentences[0].count + 1
        let stored = Session(id: "s", itemId: "item-post", status: "in_progress", phase: .itemPlayback,
                             currentTargetType: .itemTextTTS, currentTargetId: "item-post",
                             position: Position(charOffset: secondStart + 10), completionPercent: 40, playbackRate: 1)
        let playing = try XCTUnwrap(plan.playingSession(from: stored))
        XCTAssertEqual(playing.currentTargetType, .transcriptBackedMedia)
        XCTAssertEqual(playing.currentTargetId, recordingURL)
        XCTAssertEqual(playing.position.mediaTimeMs, 5_000 + Int((3_000 * 10.0 / Double(sentences[1].count)).rounded()))
        let again = plan.stored(playing, item: article())
        XCTAssertEqual(again.currentTargetType, .itemTextTTS)
        XCTAssertEqual(again.currentTargetId, "item-post")
        XCTAssertNil(again.position.mediaTimeMs)
        assertClose(again.position.charOffset, secondStart + 10, within: 1)

        var summary = stored
        summary.currentTargetType = .summaryTurnTTS
        XCTAssertNil(plan.playingSession(from: summary), "an answer or summary isn't the article")
        var finished = stored
        finished.phase = .finished
        XCTAssertNil(plan.playingSession(from: finished), "a finished article starts again, as a new session")
        var pastTheEnd = stored
        pastTheEnd.position.charOffset = text.count
        XCTAssertNil(plan.playingSession(from: pastTheEnd), "a place the recording doesn't reach stays on-device speech")
        var elsewhere = playing
        elsewhere.currentTargetId = "https://other.example/a.mp3"
        XCTAssertEqual(plan.stored(elsewhere, item: article()), elsewhere, "another target is stored as it is")
    }

    // MARK: The engine

    func testStartingAnArticleWithAMapPlaysTheRecordingAndLeavesTheArticleAlone() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)

        let started = try engine.startSession(itemId: "item-post")

        XCTAssertEqual(started.status, .playing)
        XCTAssertEqual(started.targetType, TargetType.transcriptBackedMedia.rawValue)
        XCTAssertEqual(started.targetId, recordingURL)
        XCTAssertEqual(audio.mediaPlays.map(\.targetId), [recordingURL])
        XCTAssertEqual(audio.mediaPlays.first?.timeMs, 0)
        XCTAssertTrue(audio.textPlays.isEmpty, "no on-device speech")
        XCTAssertEqual(started.sourceTranscriptStatus, "ready")

        XCTAssertNil(try repository.loadItem(id: "item-post").media, "the Library keeps a plain article")
        XCTAssertNil(try repository.loadTranscriptTimeline(itemId: "item-post"), "the map stays in the publisher_audio record")
        let sessionId = try XCTUnwrap(started.sessionId)
        let saved = try XCTUnwrap(try repository.loadSession(id: sessionId))
        XCTAssertEqual(saved.currentTargetType, .itemTextTTS, "stored as the article being read")
        XCTAssertEqual(saved.currentTargetId, "item-post")
        XCTAssertNil(saved.position.mediaTimeMs)
    }

    func testTheTextPlaceFollowsTheRecordingThroughTheMap() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")

        audio.mediaTimeMs = 6_500 // halfway through the second sentence
        let synced = try engine.syncPlaybackProgress()
        let secondStart = sentences[0].count + 1
        assertClose(synced.currentTextStart, secondStart + sentences[1].count / 2, within: 1)

        _ = try engine.pause()
        let saved = try XCTUnwrap(try repository.loadSession(id: try XCTUnwrap(engine.currentSession?.id)))
        XCTAssertEqual(saved.currentTargetType, .itemTextTTS)
        assertClose(saved.position.charOffset, secondStart + sentences[1].count / 2, within: 1)
        XCTAssertGreaterThan(saved.completionPercent, 30)
        XCTAssertNil(try repository.loadItem(id: "item-post").media)
    }

    func testAMarginRecordedDuringTheRecordingAnchorsToTheWordsTheMapGives() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")

        audio.mediaTimeMs = 6_500
        let capture = try engine.beginWrittenInterjection()
        _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "A note on the gulls")

        let sessionId = try XCTUnwrap(engine.currentSession?.id)
        let margin = try XCTUnwrap(try repository.loadInterjections(sessionId: sessionId).first)
        let expected = PreparedNarrationFallback.textOffset(mediaTimeMs: 6_500, timeline: map())
        XCTAssertEqual(margin.anchor.anchorType, .text, "an ordinary article anchor")
        XCTAssertEqual(margin.anchor.startChar, expected)
        XCTAssertNil(margin.anchor.mediaTimeMs, "nothing about the recording leaves in the anchor")
        XCTAssertNil(margin.anchor.transcriptSegmentId)
        let characters = Array(text)
        let opened = String(characters[margin.anchor.startChar..<min(margin.anchor.endChar, characters.count)])
        XCTAssertTrue(sentences[1].contains(opened.trimmingCharacters(in: .whitespaces)), "opens inside the second sentence: \(opened)")
        XCTAssertFalse(margin.anchor.anchorBefore.isEmpty && margin.anchor.anchorAfter.isEmpty, "has words around it")
        XCTAssertEqual(engine.snapshot.targetType, TargetType.transcriptBackedMedia.rawValue, "the recording carries on")
        XCTAssertNil(try repository.loadItem(id: "item-post").media)
    }

    func testAMarginOnTheRecordingOpensHearingTheRecordingAtThatPlace() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        audio.mediaTimeMs = 6_500
        let capture = try engine.beginWrittenInterjection()
        _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "A note on the gulls")
        let margin = try XCTUnwrap(try repository.loadInterjections(sessionId: try XCTUnwrap(engine.currentSession?.id)).first)
        audio.mediaPlays.removeAll()

        let played = try engine.playInterjectionAnchor(margin)

        XCTAssertEqual(played.targetType, TargetType.transcriptBackedMedia.rawValue)
        XCTAssertEqual(audio.mediaPlays.last?.targetId, recordingURL)
        let time = try XCTUnwrap(audio.mediaPlays.last?.timeMs)
        assertClose(time, 6_500, within: 300, "the time the text place maps back to")
    }

    func testWithoutAMapTheArticleKeepsOnDeviceSpeech() throws {
        for (map, status) in [(nil, nil), (nil, "no_match(0 of 3 sentences)"), (nil, "waiting_for_speech_recognition")] as [(TranscriptTimeline?, String?)] {
            let repository = repository(map: map, status: status)
            let audio = FakePublisherAudioClient()
            let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
            let started = try engine.startSession(itemId: "item-post")
            XCTAssertEqual(started.targetType, TargetType.itemTextTTS.rawValue, status ?? "no status")
            XCTAssertTrue(audio.mediaPlays.isEmpty, status ?? "no status")
            XCTAssertEqual(audio.textPlays, ["item-post"], status ?? "no status")
        }
    }

    func testAnArticleWithoutAPublisherRecordPlaysAsBefore() throws {
        let repository = InMemorySessionRepository(items: ["item-post": article()])
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        let started = try engine.startSession(itemId: "item-post")
        XCTAssertEqual(started.targetType, TargetType.itemTextTTS.rawValue)
        XCTAssertEqual(audio.textPlays, ["item-post"])
    }

    /// #2508: the app's play-start check asks the engine, which holds the plan, instead of re-reading the record.
    func testTheEngineSaysWhetherTheStartingItemPlaysItsRecording() throws {
        let withMap = SessionEngine(profile: profile(), repository: repository(map: map()), audio: FakePublisherAudioClient())
        XCTAssertFalse(withMap.playsPublisherAudio(itemId: "item-post"), "nothing started yet")
        _ = try withMap.startSession(itemId: "item-post")
        XCTAssertTrue(withMap.playsPublisherAudio(itemId: "item-post"))
        XCTAssertFalse(withMap.playsPublisherAudio(itemId: "another-item"), "only the current session's item")

        let plain = SessionEngine(profile: profile(), repository: InMemorySessionRepository(items: ["item-post": article()]),
                                  audio: FakePublisherAudioClient())
        _ = try plain.startSession(itemId: "item-post")
        XCTAssertFalse(plain.playsPublisherAudio(itemId: "item-post"), "no record: on-device speech")

        let audio = FakePublisherAudioClient()
        audio.startStatusByTarget[recordingURL] = .failed("HTTP 404")
        let failing = SessionEngine(profile: profile(), repository: repository(map: map()), audio: audio)
        _ = try failing.startSession(itemId: "item-post")
        XCTAssertFalse(failing.playsPublisherAudio(itemId: "item-post"), "a recording that failed gave way to speech")
    }

    // MARK: When the recording can't play

    private func halfwayThroughThirdSentence() -> Session {
        let start = sentences[0].count + sentences[1].count + 2
        return Session(id: "session-saved", itemId: "item-post", status: "in_progress", phase: .itemPlayback,
                       currentTargetType: .itemTextTTS, currentTargetId: "item-post",
                       position: Position(charOffset: start + 12), completionPercent: 70, playbackRate: 1)
    }

    func testARecordingThatFailsToPlayIsReadAloudFromTheSamePlace() throws {
        for failure in ["HTTP 404", "The Internet connection appears to be offline.", "The operation could not be completed"] {
            let repository = repository(map: map())
            let saved = halfwayThroughThirdSentence()
            try repository.saveSession(saved)
            let audio = FakePublisherAudioClient()
            audio.startStatusByTarget[recordingURL] = .failed(failure)
            let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)

            _ = try engine.inspectSession(sessionId: saved.id)
            XCTAssertTrue(audio.mediaPlays.isEmpty && audio.textPlays.isEmpty, "inspecting plays nothing yet")
            let resumed = try engine.resumePlayback()

            XCTAssertEqual(audio.mediaPlays.map(\.targetId), [recordingURL], "the recording is tried first: \(failure)")
            XCTAssertEqual(resumed.status, .playing, failure)
            XCTAssertEqual(resumed.targetType, TargetType.itemTextTTS.rawValue, failure)
            XCTAssertEqual(audio.textPlays.last, "item-post", failure)
            assertClose(engine.currentSession?.position.charOffset, saved.position.charOffset, within: 2, failure)
            XCTAssertEqual(resumed.lastFailure, "publisher_audio_unavailable:\(failure)")
            let stored = try XCTUnwrap(try repository.loadSession(id: saved.id))
            XCTAssertEqual(stored.currentTargetType, .itemTextTTS)
            XCTAssertNil(try repository.loadItem(id: "item-post").media)
            XCTAssertNotNil(try repository.loadPublisherAudio(itemId: "item-post")?.textMap, "the record is kept for next time")
        }
    }

    func testARecordingThatNeverStartsGivesWayWithinTheStartTimeout() throws {
        let repository = repository(map: map())
        let saved = halfwayThroughThirdSentence()
        try repository.saveSession(saved)
        let audio = FakePublisherAudioClient()
        audio.startStatusByTarget[recordingURL] = .pending
        var clock = Date(timeIntervalSince1970: 1_000)
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio,
                                   playbackStartTimeout: 10, now: { clock })

        _ = try engine.inspectSession(sessionId: saved.id)
        XCTAssertEqual(try engine.resumePlayback().status, .starting)
        clock = clock.addingTimeInterval(9)
        XCTAssertEqual(try engine.syncPlaybackProgress().status, .starting, "still within the 10 s")
        clock = clock.addingTimeInterval(2)
        let after = try engine.syncPlaybackProgress()

        XCTAssertEqual(after.status, .playing, "never left in starting")
        XCTAssertEqual(after.targetType, TargetType.itemTextTTS.rawValue)
        XCTAssertEqual(after.lastFailure, "publisher_audio_unavailable:playback_start_timeout")
        assertClose(engine.currentSession?.position.charOffset, saved.position.charOffset, within: 2)
    }

    func testAStartThatFailsOpeningTheArticleReadsItFromTheMappedBeginning() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        audio.startStatusByTarget[recordingURL] = .failed("HTTP 404")
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)

        let started = try engine.startSession(itemId: "item-post")

        XCTAssertEqual(started.status, .playing)
        XCTAssertEqual(started.targetType, TargetType.itemTextTTS.rawValue)
        XCTAssertEqual(engine.currentSession?.position.charOffset, 0)
        XCTAssertEqual(audio.textPlays, ["item-post"])

        // The same failure isn't waited out again while the app stays open.
        audio.mediaPlays.removeAll()
        audio.textPlays.removeAll()
        let again = try engine.startSession(itemId: "item-post")
        XCTAssertEqual(again.targetType, TargetType.itemTextTTS.rawValue)
        XCTAssertTrue(audio.mediaPlays.isEmpty)
    }

    func testAFallbackLeavesAnArticleWithItsOwnNarrationPlayableAndUnchanged() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("narration-\(UUID().uuidString).caf")
        try Data("audio".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let narration = ItemMedia(sourceType: .generatedTTSPrerendered, url: file.absoluteString, nativeMediaId: file.absoluteString)
        let repository = repository(map: map(), item: article(media: narration))
        let audio = FakePublisherAudioClient()
        audio.startStatusByTarget[recordingURL] = .failed("HTTP 404")
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        XCTAssertEqual(try repository.loadItem(id: "item-post").media, narration, "a failed recording is not a reason to touch the narration")
    }

    // MARK: Chapters, places the map doesn't cover, and retries

    func testAChapterJumpFindsItsTimeInTheRecording() throws {
        let repository = repository(map: map())
        let second = sentences[0].count + 1
        let third = second + sentences[1].count + 1
        try repository.saveListeningMap(ListeningMap(id: "map", itemId: "item-post", overview: "", chapters: [
            Chapter(id: "c1", title: "Harbour", startChar: 0, endChar: second, percent: 0),
            Chapter(id: "c2", title: "Fog", startChar: third, endChar: text.count, percent: 66)
        ]))
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")

        let jumped = try engine.jumpToChapter(chapterId: "c2")

        XCTAssertEqual(jumped.targetType, TargetType.transcriptBackedMedia.rawValue)
        XCTAssertEqual(engine.currentSession?.position.mediaTimeMs, 9_000, "the start of the third sentence in the recording")
        XCTAssertEqual(engine.currentSession?.position.chapterId, "c2")
        XCTAssertNil(try repository.loadItem(id: "item-post").media)
    }

    /// #6278: once the article plays its publisher's recording, the app's chapter row, Next chapter and Skim read the
    /// chapters from here. With none, the arrows vanished on the voice switch while the Timeline still listed them.
    func testTheRecordingsChaptersAreThereForTheChapterControlsOnlyWhileItPlays() throws {
        let repository = repository(map: map())
        let second = sentences[0].count + 1
        let third = second + sentences[1].count + 1
        try repository.saveListeningMap(ListeningMap(id: "map", itemId: "item-post", overview: "", chapters: [
            Chapter(id: "c1", title: "Harbour", startChar: 0, endChar: second, percent: 0),
            Chapter(id: "c2", title: "Fog", startChar: third, endChar: text.count, percent: 66)
        ]))
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        XCTAssertEqual(engine.publisherRecordingChapters(itemId: "item-post"), [], "nothing before the article plays")

        let started = try engine.startSession(itemId: "item-post")
        XCTAssertEqual(started.targetType, TargetType.transcriptBackedMedia.rawValue)
        let chapters = engine.publisherRecordingChapters(itemId: "item-post")
        XCTAssertEqual(chapters.map(\.id), ["c1", "c2"], "the article's own chapter ids, so a jump finds them")
        XCTAssertEqual(chapters.map(\.startMs), [1_000, 9_000], "placed in the recording")
        XCTAssertEqual(engine.publisherRecordingChapters(itemId: "another-item"), [])

        // What the app's chapter row makes of it: the item has no media chapters or scenes of its own.
        let playing = PlayingMediaChapters.chapters(itemMediaChapters: [], recordingChapters: chapters)
        let count = NextChapterSummaryRule.chapterRowChapterCount(
            isTextReading: false, textChapterCount: 2, mediaChapters: playing, scenes: [])
        XCTAssertTrue(NextChapterSummaryRule.showsChapterRow(isSkimSource: true, hasSkimAffordance: false, chapterCount: count),
                      "the arrows stay when the voice switches to the recording")

        let jumped = try engine.jumpToChapter(chapterId: chapters[1].id)
        XCTAssertEqual(jumped.targetType, TargetType.transcriptBackedMedia.rawValue)
        XCTAssertEqual(engine.currentSession?.position.mediaTimeMs, 9_000, "Next chapter lands on the chapter in the recording")

        try repository.savePublisherAudioChoice(appVoice())
        _ = try engine.replanVoice(itemId: "item-post", retryNow: false)
        XCTAssertEqual(engine.publisherRecordingChapters(itemId: "item-post"), [],
                       "with the app's voice the article's text chapters are the row's again")
    }

    func testTheRecordingsChapterTimesWinOverTheItemsOwnAndScenesComeLast() {
        let own = [MediaTimelineChapter(id: "c1", title: "One", startMs: 5_000, transcriptSegmentId: "n1")]
        let recording = [MediaTimelineChapter(id: "c1", title: "One", startMs: 7_000, transcriptSegmentId: "p1")]
        let scenes = [MediaTimelineChapter(id: "s1", title: "Scene", startMs: 2_000, transcriptSegmentId: "s1")]
        XCTAssertEqual(PlayingMediaChapters.chapters(itemMediaChapters: own, recordingChapters: recording), recording)
        XCTAssertEqual(PlayingMediaChapters.chapters(itemMediaChapters: own, recordingChapters: []), own)
        XCTAssertEqual(PlayingMediaChapters.chaptersOrScenes(itemMediaChapters: [], recordingChapters: [], scenes: scenes), scenes)
        XCTAssertEqual(PlayingMediaChapters.chaptersOrScenes(itemMediaChapters: [], recordingChapters: recording, scenes: scenes), recording)
    }

    func testAChapterNothingMatchesInAMediaSessionSaysSo() throws {
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository(map: map()), audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        XCTAssertThrowsError(try engine.jumpToChapter(chapterId: "nope")) {
            XCTAssertEqual($0 as? ChapterJumpUnavailable, ChapterJumpUnavailable())
        }
    }

    /// The map keeps only 80% of the article, so its last sentence can be missing.
    private func mapWithoutTheLastSentence() -> TranscriptTimeline {
        let full = map()
        return TranscriptTimeline(segments: Array(full.segments.dropLast()), chapters: [], durationMs: full.durationMs)
    }

    func testAMarginInAPlaceTheRecordingDoesntReachIsHeardWithOnDeviceSpeech() throws {
        let repository = repository(map: mapWithoutTheLastSentence())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        let third = sentences[0].count + sentences[1].count + 2
        let margin = Interjection(
            id: "ij-001", itemId: "item-post", sessionId: try XCTUnwrap(engine.currentSession?.id), targetType: .item, targetId: "item-post",
            createdAt: Date(timeIntervalSince1970: 1), roughPercent: 70,
            anchor: Anchor(anchorType: .text, startChar: third + 3, endChar: third + 8, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: nil, cleanedTranscript: nil,
            displayText: "A note", status: "active")
        try repository.saveInterjection(margin)

        let played = try engine.playInterjectionAnchor(margin)

        XCTAssertEqual(played.targetType, TargetType.itemTextTTS.rawValue)
        XCTAssertEqual(engine.currentSession?.position.charOffset, third + 3)
    }

    func testASeekToAPlaceTheRecordingDoesntReachReadsOnWithOnDeviceSpeech() throws {
        let repository = repository(map: mapWithoutTheLastSentence())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        let third = sentences[0].count + sentences[1].count + 2

        let seeked = try engine.seekText(toCharOffset: third + 5)

        XCTAssertEqual(seeked.targetType, TargetType.itemTextTTS.rawValue)
        XCTAssertEqual(engine.currentSession?.position.charOffset, third + 5)
        XCTAssertEqual(audio.textPlays.last, "item-post")
        XCTAssertNil(try repository.loadItem(id: "item-post").media)
    }

    /// The map keeps 80% of the article, so a sentence in the middle can be missing. The recording still
    /// speaks it, between the end of the sentence before and the start of the sentence after.
    private func mapWithoutTheMiddleSentence() -> TranscriptTimeline {
        let full = map()
        return TranscriptTimeline(segments: [full.segments[0], full.segments[2]], chapters: [], durationMs: full.durationMs)
    }

    func testAMarginInAMissingMiddleSentenceHearsThatSentenceInTheRecording() throws {
        let repository = repository(map: mapWithoutTheMiddleSentence())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        let second = sentences[0].count + 1
        let margin = Interjection(
            id: "ij-001", itemId: "item-post", sessionId: try XCTUnwrap(engine.currentSession?.id), targetType: .item, targetId: "item-post",
            createdAt: Date(timeIntervalSince1970: 1), roughPercent: 40,
            anchor: Anchor(anchorType: .text, startChar: second + 5, endChar: second + 10, anchorBefore: "", anchorAfter: ""),
            audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: nil, cleanedTranscript: nil,
            displayText: "A note", status: "active")
        try repository.saveInterjection(margin)

        let played = try engine.playInterjectionAnchor(margin)

        XCTAssertEqual(played.targetType, TargetType.transcriptBackedMedia.rawValue)
        let heardAt = try XCTUnwrap(engine.currentSession?.position.mediaTimeMs)
        XCTAssertGreaterThanOrEqual(heardAt, 4_000, "after the first sentence ends")
        XCTAssertLessThan(heardAt, 9_000, "not the third sentence's start (9 s)")
    }

    func testASeekIntoAMissingMiddleSentenceHearsThatSentenceInTheRecording() throws {
        let repository = repository(map: mapWithoutTheMiddleSentence())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        let second = sentences[0].count + 1

        let seeked = try engine.seekText(toCharOffset: second + 5)

        XCTAssertEqual(seeked.targetType, TargetType.transcriptBackedMedia.rawValue)
        let heardAt = try XCTUnwrap(engine.currentSession?.position.mediaTimeMs)
        XCTAssertGreaterThanOrEqual(heardAt, 4_000)
        XCTAssertLessThan(heardAt, 9_000)
    }

    // MARK: A jump to a sentence the map left out (#6744)

    /// The Now tab's "Play from here" seeks to a sentence's start (#5936). On a sentence the map left out, the seek used to
    /// land at the end of the sentence before, and the recording's place read back as that end, so the sentence before
    /// stayed lit for the whole of the missing one.
    func testASeekToAMissingSentencesStartLightsThatSentence() throws {
        let repository = repository(map: mapWithoutTheMiddleSentence())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        let second = sentences[0].count + 1

        _ = try engine.seekText(toCharOffset: second)
        let synced = try engine.syncPlaybackProgress()

        let place = try XCTUnwrap(synced.currentTextStart)
        XCTAssertGreaterThanOrEqual(place, second, "the recording's place reads back inside the tapped sentence")
        var scene = PlaybackNowSceneState(text: text)
        scene.move(offset: place, byListenerControl: true)
        XCTAssertEqual(scene.litSentenceID, second, "the tapped sentence is lit, not the one before")
    }

    /// A navigation seek may land up to a quarter second either side of the time asked for (the player's tolerance). A
    /// jump to a missing sentence's start that lands that early, inside the sentence before, still lights the missing
    /// sentence; once the recording is past the seek's reach the place follows the map again.
    func testAJumpThatLandsEarlyStillLightsTheMissingSentence() throws {
        let repository = repository(map: mapWithoutTheMiddleSentence())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        let second = sentences[0].count + 1
        _ = try engine.seekText(toCharOffset: second)
        let asked = try XCTUnwrap(engine.currentSession?.position.mediaTimeMs)
        let tolerance = PublisherAudioPlayback.seekToleranceMs

        for landed in [asked - tolerance, asked, asked + tolerance] {
            audio.mediaTimeMs = landed
            var scene = PlaybackNowSceneState(text: text)
            scene.move(offset: try XCTUnwrap(try engine.syncPlaybackProgress().currentTextStart), byListenerControl: true)
            XCTAssertEqual(scene.litSentenceID, second, "landed at \(landed) ms for \(asked) ms")
        }
        audio.mediaTimeMs = 3_000 // a scrub back into the first sentence: the map again
        _ = try engine.seekMedia(toMediaTimeMs: 3_000)
        XCTAssertLessThan(try XCTUnwrap(try engine.syncPlaybackProgress().currentTextStart), sentences[0].count)
    }

    /// A place read from the recording and kept (a pause, a relaunch, a switch of item) plays again no later than where it
    /// was read inside a missing stretch: nothing is skipped on a resume (the 67192b1 audit).
    func testAStoredPlaceInAMissingStretchResumesNoLaterThanItWasHeard() throws {
        let playback = try XCTUnwrap(PublisherAudioPlayback.plan(for: article(), record: record(map: mapWithoutTheMiddleSentence())))
        // The stretch from 4 s to 9 s, where the second sentence is spoken. (Inside a placed sentence both directions
        // round to the nearest character, as for generated narration, so a resume there can be a character's share either
        // way; this PR does not change that.)
        for heardAt in stride(from: 4_000, to: 9_000, by: 11) {
            let resumesAt = try XCTUnwrap(playback.mediaTimeMs(textOffset: playback.textOffset(mediaTimeMs: heardAt)))
            XCTAssertLessThanOrEqual(resumesAt, heardAt)
            XCTAssertGreaterThan(resumesAt, heardAt - 200, "and close to it")
        }
    }

    /// The app's voice, chosen while the recording speaks a missing sentence, reads on from that sentence, not from the
    /// end of the sentence before.
    func testTheAppsVoiceChosenInAMissingSentenceReadsOnFromIt() throws {
        let repository = repository(map: mapWithoutTheMiddleSentence())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        audio.mediaTimeMs = 6_500 // the recording speaks the missing second sentence
        _ = try engine.syncPlaybackProgress()
        let second = sentences[0].count + 1

        try repository.savePublisherAudioChoice(appVoice())
        let reading = try engine.replanVoice(itemId: "item-post", retryNow: false)

        XCTAssertEqual(reading.targetType, TargetType.itemTextTTS.rawValue)
        let offset = try XCTUnwrap(engine.currentSession?.position.charOffset)
        XCTAssertGreaterThanOrEqual(offset, second, "reads on from the missing sentence")
        XCTAssertLessThan(offset, second + sentences[1].count)
    }

    /// Every start of a run of missing sentences, each the same length or not, maps to a time that reads back inside that
    /// sentence, and the recording's place moves on through the run as it plays.
    func testEveryMissingSentenceInARunReadsBackAsItself() throws {
        let words = [
            "One placed opening sentence.",
            "A short one.",
            "Then a much longer sentence that the map could not place at all, with commas.",
            "Then another.",
            "And a placed last sentence."
        ]
        var starts: [Int] = []
        var cursor = 0
        for sentence in words {
            starts.append(cursor)
            cursor += sentence.count + 1
        }
        let first = MediaTimelineSegment(id: "p1", startMs: 0, endMs: 2_000, startChar: 0, endChar: words[0].count, text: words[0])
        let last = MediaTimelineSegment(id: "p5", startMs: 20_000, endMs: 22_000, startChar: starts[4],
                                        endChar: starts[4] + words[4].count, text: words[4])
        let item = Item(id: "item-post", title: "A run", mediaType: "text", text: words.joined(separator: " "),
                        externalReference: "https://example.com/run", status: "ready")
        let record = PublisherAudio(itemId: "item-post", audioURL: recordingURL, durationMs: 22_000, detectedFrom: "feed_enclosure",
                                    textMap: TranscriptTimeline(segments: [first, last], chapters: [], durationMs: 22_000),
                                    textMapStatus: "aligned(2 of 5 sentences)")
        let playback = try XCTUnwrap(PublisherAudioPlayback.plan(for: item, record: record))

        var previousTime = 2_000
        for index in 1...3 {
            let time = try XCTUnwrap(playback.mediaTimeMs(textOffset: starts[index]), "sentence \(index + 1)")
            XCTAssertGreaterThan(time, previousTime, "sentence \(index + 1) is heard after the one before it")
            XCTAssertLessThan(time, 20_000)
            let back = playback.textOffset(mediaTimeMs: time)
            XCTAssertGreaterThanOrEqual(back, starts[index], "sentence \(index + 1) reads back as itself")
            XCTAssertLessThan(back, starts[index + 1], "sentence \(index + 1) reads back as itself")
            previousTime = time
        }
        for inside in [0, 1_000, 21_000, 22_000] {
            XCTAssertEqual(playback.textOffset(mediaTimeMs: inside),
                           PreparedNarrationFallback.textOffset(mediaTimeMs: inside, timeline: playback.timeline),
                           "a time inside or after a placed sentence reads as before")
        }
        XCTAssertLessThan(playback.textOffset(mediaTimeMs: 19_999), starts[4], "the stretch never reads as the next placed sentence")
    }

    func testAMissingMiddleSentenceIsHeardInTheStretchBetweenItsNeighbours() throws {
        let playback = try XCTUnwrap(PublisherAudioPlayback.plan(for: article(), record: record(map: mapWithoutTheMiddleSentence())))
        let second = sentences[0].count + 1

        // The first sentence ends at 4 s and the third starts at 9 s: the missing sentence is spoken in between.
        let midSentence = try XCTUnwrap(playback.mediaTimeMs(textOffset: second + 5))
        XCTAssertGreaterThan(midSentence, 4_000, "inside the sentence, not from the end of the one before")
        XCTAssertLessThan(midSentence, 9_000, "not the third sentence's start")
        XCTAssertEqual(playback.mediaTimeMs(textOffset: second - 1), 4_000, "the space after the first sentence")
        XCTAssertEqual(playback.mediaTimeMs(textOffset: 0), 1_000)
        XCTAssertEqual(playback.mediaTimeMs(textOffset: sentences[0].count + sentences[1].count + 2), 9_000)
        XCTAssertNil(playback.mediaTimeMs(textOffset: text.count + 5), "past the last placed sentence")
    }

    /// The Test Desk's publisher-voice article (#6744): a UI-test launch seeds it, the app's own admission keeps its
    /// record, it plays the recording, and a jump to each sentence the map left out reads back as that sentence.
    func testTheTestDesksPublisherVoiceArticlePlaysItsRecordingAndLightsAJumpedToMissingSentence() throws {
        let seed = UITestingLaunchSeed(arguments: ["SpokenMarginsApp", "--ui-testing"],
                                       environment: ["SPOKEN_MARGINS_UI_TEST_PUBLISHER_VOICE": "1"])
        XCTAssertEqual(seed, .publisherVoiceArticle)
        XCTAssertTrue(seed.writesLibrary)
        let item = try XCTUnwrap(seed.item)
        XCTAssertEqual(item.id, UITestingLaunchSeed.publisherVoiceItemId)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("publisher-voice-seed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SQLiteSessionStore(path: directory.appendingPathComponent("library.sqlite").path)
        try store.seed(item: item)
        try store.savePodcastDownload(UITestingLaunchSeed.publisherVoiceDownload(bytesWritten: 1_000))
        let saved = try XCTUnwrap(try store.savePublisherAudioIfItemExists(UITestingLaunchSeed.publisherVoiceRecord()).saved,
                                  "the app's admission keeps the seeded record")
        XCTAssertNotNil(saved.textMapStatus, "a map status, so the mapper never writes over the map")
        let download = try XCTUnwrap(try store.loadPodcastDownload(itemId: item.id))
        XCTAssertEqual(download.state, .availableOffline)

        let playback = try XCTUnwrap(PublisherAudioPlayback.plan(for: item, record: try store.loadPublisherAudio(itemId: item.id)),
                                     "the article plays its recording")
        let starts = UITestingLaunchSeed.publisherVoiceSentenceStarts
        var scene = PlaybackNowSceneState(text: UITestingLaunchSeed.publisherVoiceText)
        for index in UITestingLaunchSeed.publisherVoiceUnplacedSentences.sorted() {
            let time = try XCTUnwrap(playback.mediaTimeMs(textOffset: starts[index]))
            scene.move(offset: playback.textOffset(mediaTimeMs: time), byListenerControl: true)
            XCTAssertEqual(scene.litSentenceID, starts[index], "sentence \(index + 1), left out of the map, is lit after its jump")
        }
    }

    func testAMarginHearsTheRecordingEvenWhenOldNarrationOfADifferentLengthIsStored() throws {
        let repository = repository(map: map())
        try repository.saveTranscriptTimeline(SourceTranscriptTimeline(
            id: "old-narration", itemId: "item-post", createdAt: Date(timeIntervalSince1970: 1),
            timeline: TranscriptTimeline(segments: [
                MediaTimelineSegment(id: "n1", startMs: 0, endMs: 5_000, startChar: 0, endChar: text.count, text: text)
            ], chapters: [], durationMs: 5_000)))
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        audio.mediaTimeMs = 10_500
        let capture = try engine.beginWrittenInterjection()
        _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "On the fog")
        let margin = try XCTUnwrap(try repository.loadInterjections(sessionId: try XCTUnwrap(engine.currentSession?.id)).first)

        let played = try engine.playInterjectionAnchor(margin)

        XCTAssertEqual(played.targetType, TargetType.transcriptBackedMedia.rawValue)
        assertClose(audio.mediaPlays.last?.timeMs, 10_500, within: 400)
    }

    func testAFailedRecordingIsTriedAgainLaterOrWhenTheRecordChanges() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        audio.startStatusByTarget[recordingURL] = .failed("offline")
        var clock = Date(timeIntervalSince1970: 1_000)
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio, now: { clock })
        _ = try engine.startSession(itemId: "item-post")
        XCTAssertEqual(engine.snapshot.targetType, TargetType.itemTextTTS.rawValue)

        audio.startStatusByTarget[recordingURL] = nil // back online
        clock = clock.addingTimeInterval(60)
        XCTAssertEqual(try engine.startSession(itemId: "item-post").targetType, TargetType.itemTextTTS.rawValue, "not straight away")

        clock = clock.addingTimeInterval(11 * 60)
        XCTAssertEqual(try engine.startSession(itemId: "item-post").targetType, TargetType.transcriptBackedMedia.rawValue, "later")

        audio.startStatusByTarget[recordingURL] = .failed("offline")
        _ = try engine.startSession(itemId: "item-post")
        XCTAssertEqual(engine.snapshot.targetType, TargetType.itemTextTTS.rawValue)
        audio.startStatusByTarget["https://publisher.example/post/new-voiceover.mp3"] = nil
        repository.publisherAudio["item-post"] = record(map: map(), url: "https://publisher.example/post/new-voiceover.mp3")
        XCTAssertEqual(try engine.startSession(itemId: "item-post").targetType, TargetType.transcriptBackedMedia.rawValue, "another recording")
    }

    // MARK: What is stored

    func testAFreshAppResumesTheStoredArticleOnTheRecordingAtTheSamePlace() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("publisher-playback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try SQLiteSessionStore(path: directory.appendingPathComponent("library.sqlite").path)
        try store.saveItem(article())
        try store.savePublisherAudio(record(map: map()))
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: store, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        audio.mediaTimeMs = 6_500
        let capture = try engine.beginWrittenInterjection()
        _ = try engine.saveWrittenInterjection(captureId: capture.id, text: "On the gulls")
        audio.mediaTimeMs = 10_500 // in the third sentence
        _ = try engine.syncPlaybackProgress()
        _ = try engine.pause()
        let sessionId = try XCTUnwrap(engine.currentSession?.id)

        // What Build 29 would see: a plain article, its session reading the article, a Margin on its text.
        let reopened = try SQLiteSessionStore(path: directory.appendingPathComponent("library.sqlite").path)
        let item = try reopened.loadItem(id: "item-post")
        XCTAssertNil(item.media)
        XCTAssertEqual(item.mediaType, "text")
        XCTAssertNil(try reopened.loadTranscriptTimeline(itemId: "item-post"))
        let stored = try XCTUnwrap(try reopened.loadSession(id: sessionId))
        XCTAssertEqual(stored.currentTargetType, .itemTextTTS)
        XCTAssertEqual(stored.currentTargetId, "item-post")
        XCTAssertNil(stored.position.mediaTimeMs)
        XCTAssertGreaterThan(stored.position.charOffset, sentences[0].count + sentences[1].count + 2)
        let margin = try XCTUnwrap(try reopened.loadInterjections(sessionId: sessionId).first)
        XCTAssertEqual(margin.anchor.anchorType, .text)
        XCTAssertLessThanOrEqual(margin.anchor.endChar, text.count)
        XCTAssertEqual(SQLiteSessionStore.schemaVersion(atPath: directory.appendingPathComponent("library.sqlite").path), 5)

        // The current build, opened fresh, carries on with the recording where it was left.
        let freshAudio = FakePublisherAudioClient()
        let fresh = SessionEngine(profile: profile(), repository: reopened, audio: freshAudio)
        let inspected = try fresh.inspectSession(sessionId: sessionId)
        XCTAssertEqual(inspected.targetType, TargetType.transcriptBackedMedia.rawValue)
        _ = try fresh.resumePlayback()
        XCTAssertEqual(freshAudio.mediaPlays.last?.targetId, recordingURL)
        assertClose(freshAudio.mediaPlays.last?.timeMs, 10_500, within: 400)
        XCTAssertTrue(freshAudio.textPlays.isEmpty)
        XCTAssertNil(try reopened.loadItem(id: "item-post").media)
    }

    func testAnArticleSessionStaysOnDeviceSpeechWhenItsRecordingHasNoMapYet() throws {
        let repository = repository(map: nil, status: nil)
        let saved = halfwayThroughThirdSentence()
        try repository.saveSession(saved)
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        let inspected = try engine.inspectSession(sessionId: saved.id)
        XCTAssertNotEqual(inspected.targetType, TargetType.transcriptBackedMedia.rawValue)
        _ = try engine.resumePlayback()
        XCTAssertTrue(audio.mediaPlays.isEmpty)
        XCTAssertEqual(audio.textPlays, ["item-post"])
    }

    // MARK: The map arrives while the article is read aloud (#2789)

    /// An article started before its recording's map was ready: on-device speech is reading, in the third sentence.
    private func readingAloud(map: TranscriptTimeline?) throws -> (SessionEngine, InMemorySessionRepository, FakePublisherAudioClient, Session) {
        let repository = repository(map: map, status: map == nil ? nil : "aligned(3 of 3 sentences)")
        let saved = halfwayThroughThirdSentence()
        try repository.saveSession(saved)
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.inspectSession(sessionId: saved.id)
        _ = try engine.resumePlayback()
        return (engine, repository, audio, saved)
    }

    func testAMapThatArrivesWhileTheArticleIsReadAloudHandsOverToTheRecordingAtTheSamePlace() throws {
        let (engine, repository, audio, saved) = try readingAloud(map: nil)
        XCTAssertEqual(audio.textPlays, ["item-post"])
        XCTAssertNil(try engine.adoptPublisherAudioIfReady(), "no map yet: nothing changes")
        XCTAssertTrue(audio.mediaPlays.isEmpty)

        repository.publisherAudio["item-post"] = record(map: map())
        let switched = try XCTUnwrap(try engine.adoptPublisherAudioIfReady())

        XCTAssertEqual(switched.status, .playing)
        XCTAssertEqual(switched.targetType, TargetType.transcriptBackedMedia.rawValue)
        XCTAssertEqual(audio.mediaPlays.map(\.targetId), [recordingURL])
        assertClose(audio.mediaPlays.last?.timeMs, 9_000 + 3_000 * (saved.position.charOffset - (sentences[0].count + sentences[1].count + 2)) / sentences[2].count, within: 1_500,
                    "the third sentence of the recording")
        XCTAssertGreaterThanOrEqual(audio.mediaPlays.last?.timeMs ?? 0, 9_000)
    }

    func testAfterTheHandOverTheArticleIsStillAnArticleInTheLibrary() throws {
        let (engine, repository, _, saved) = try readingAloud(map: nil)
        repository.publisherAudio["item-post"] = record(map: map())
        _ = try engine.adoptPublisherAudioIfReady()

        let item = try repository.loadItem(id: "item-post")
        XCTAssertNil(item.media, "the recording is never stored on the article")
        let stored = try XCTUnwrap(try repository.loadSession(id: saved.id))
        XCTAssertEqual(stored.currentTargetType, .itemTextTTS, "Build 29 resumes it as an article")
        XCTAssertEqual(stored.currentTargetId, "item-post")
        XCTAssertGreaterThanOrEqual(stored.position.charOffset, saved.position.charOffset - 2)
    }

    func testAnArticleAlreadyOnTheRecordingIsNotSwitchedAgain() throws {
        let (engine, repository, audio, _) = try readingAloud(map: nil)
        repository.publisherAudio["item-post"] = record(map: map())
        XCTAssertNotNil(try engine.adoptPublisherAudioIfReady())
        XCTAssertNil(try engine.adoptPublisherAudioIfReady())
        XCTAssertEqual(audio.mediaPlays.count, 1)
    }

    func testAPausedArticleIsNotSwitchedItResumesOnTheRecordingInstead() throws {
        let (engine, repository, audio, _) = try readingAloud(map: nil)
        _ = try engine.pause()
        repository.publisherAudio["item-post"] = record(map: map())

        XCTAssertNil(try engine.adoptPublisherAudioIfReady())
        XCTAssertTrue(audio.mediaPlays.isEmpty)
    }

    func testAMapThatDoesNotReachThePlaceKeepsOnDeviceSpeech() throws {
        let (engine, repository, audio, _) = try readingAloud(map: nil)
        let firstSentenceOnly = TranscriptTimeline(segments: Array(map().segments.prefix(1)), chapters: [], durationMs: 13_000)
        repository.publisherAudio["item-post"] = record(map: firstSentenceOnly)

        XCTAssertNil(try engine.adoptPublisherAudioIfReady())
        XCTAssertTrue(audio.mediaPlays.isEmpty)
        XCTAssertEqual(engine.snapshot.targetType, TargetType.itemTextTTS.rawValue)
    }

    func testARecordingThatCannotStartLeavesTheArticleReadingAloud() throws {
        struct NoPlayer: Error {}
        let (engine, repository, audio, saved) = try readingAloud(map: nil)
        audio.mediaPlayError = NoPlayer()
        repository.publisherAudio["item-post"] = record(map: map())

        XCTAssertThrowsError(try engine.adoptPublisherAudioIfReady())

        XCTAssertEqual(engine.snapshot.targetType, TargetType.itemTextTTS.rawValue)
        XCTAssertEqual(engine.snapshot.status, .playing)
        XCTAssertEqual(audio.textPlays.last, "item-post", "reading aloud went on")
        assertClose(engine.currentSession?.position.charOffset, saved.position.charOffset, within: 2)
    }

    // MARK: The listener's voice choice (#4640)

    private func appVoice(_ prefers: Bool = true) -> PublisherAudioChoice {
        PublisherAudioChoice(itemId: "item-post", prefersAppVoice: prefers, chosenAt: Date(timeIntervalSince1970: 1_000))
    }

    func testChoosingTheAppsVoicePlansAsIfThereWereNoRecord() {
        let item = article()
        XCTAssertNotNil(PublisherAudioPlayback.plan(for: item, record: record(map: map())))
        XCTAssertNil(PublisherAudioPlayback.plan(for: item, record: record(map: map()), choice: appVoice()))
        XCTAssertEqual(PublisherAudioPlayback.plan(for: item, record: record(map: map()), choice: appVoice()),
                       PublisherAudioPlayback.plan(for: item, record: nil))
        XCTAssertNotNil(PublisherAudioPlayback.plan(for: item, record: record(map: map()), choice: appVoice(false)))
        var otherItems = appVoice()
        otherItems.itemId = "another-item"
        XCTAssertNotNil(PublisherAudioPlayback.plan(for: item, record: record(map: map()), choice: otherItems),
                        "another article's choice changes nothing here")
    }

    func testTheSnapshotNamesTheRecordingsSourceWhileItPlays() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)

        let started = try engine.startSession(itemId: "item-post")
        XCTAssertEqual(started.publisherAudioSource, "feed_enclosure")
        XCTAssertEqual(try engine.pause().publisherAudioSource, "feed_enclosure", "paused on the recording")
        XCTAssertEqual(try engine.reconcileSystemInitiatedPause().publisherAudioSource, "feed_enclosure", "an interruption")
        XCTAssertEqual(try engine.resumePlaybackAfterInterruption().publisherAudioSource, "feed_enclosure", "after it ends")
    }

    func testTheSnapshotHasNoSourceAfterTheRecordingFails() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        audio.startStatusByTarget[recordingURL] = .failed("offline")
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)

        let started = try engine.startSession(itemId: "item-post")

        XCTAssertEqual(started.targetType, TargetType.itemTextTTS.rawValue)
        XCTAssertNil(engine.snapshot.publisherAudioSource)
    }

    func testUseTheAppsVoiceReadsOnFromTheSameSentenceAndPlayPublishersAudioComesBack() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        audio.mediaTimeMs = 10_500 // in the third sentence
        _ = try engine.syncPlaybackProgress()
        let thirdSentence = sentences[0].count + sentences[1].count + 2

        try repository.savePublisherAudioChoice(appVoice())
        let reading = try engine.replanVoice(itemId: "item-post", retryNow: false)

        XCTAssertEqual(reading.targetType, TargetType.itemTextTTS.rawValue)
        XCTAssertEqual(reading.status, .playing)
        XCTAssertNil(reading.publisherAudioSource)
        XCTAssertEqual(audio.textPlays, ["item-post"])
        let offset = try XCTUnwrap(engine.currentSession?.position.charOffset)
        XCTAssertGreaterThanOrEqual(offset, thirdSentence)
        XCTAssertNil(reading.lastFailure, "a listener's switch is not a failure")
        XCTAssertEqual(try engine.replanVoice(itemId: "item-post", retryNow: false).targetType, TargetType.itemTextTTS.rawValue)
        XCTAssertEqual(audio.textPlays.count, 1, "asking again for the voice already reading changes nothing")

        try repository.deletePublisherAudioChoice(itemId: "item-post")
        let back = try engine.replanVoice(itemId: "item-post", retryNow: true)

        XCTAssertEqual(back.targetType, TargetType.transcriptBackedMedia.rawValue)
        XCTAssertEqual(back.publisherAudioSource, "feed_enclosure")
        XCTAssertGreaterThanOrEqual(audio.mediaPlays.last?.timeMs ?? 0, 9_000, "the third sentence of the recording")
        XCTAssertEqual(try engine.replanVoice(itemId: "item-post", retryNow: true).targetType, TargetType.transcriptBackedMedia.rawValue)
        XCTAssertEqual(audio.mediaPlays.count, 2, "asking again changes nothing")
    }

    /// The place comes from the player's live clock, not the last progress tick: no tick runs between the
    /// recording reaching the third sentence and the tap.
    func testUseTheAppsVoiceReadsTheLiveClockWithoutAProgressTick() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        audio.mediaTimeMs = 10_500 // in the third sentence, never ticked
        let thirdSentence = sentences[0].count + sentences[1].count + 2

        try repository.savePublisherAudioChoice(appVoice())
        _ = try engine.replanVoice(itemId: "item-post", retryNow: false)

        XCTAssertGreaterThanOrEqual(try XCTUnwrap(engine.currentSession?.position.charOffset), thirdSentence)
    }

    /// Leaving the recording by choice must not hold it back for ten minutes, as a failure does.
    func testTheAppsVoiceByChoiceLeavesNoHoldOnTheRecording() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        try repository.savePublisherAudioChoice(appVoice())
        _ = try engine.replanVoice(itemId: "item-post", retryNow: false)

        try repository.deletePublisherAudioChoice(itemId: "item-post")
        let back = try engine.replanVoice(itemId: "item-post", retryNow: false)

        XCTAssertEqual(back.targetType, TargetType.transcriptBackedMedia.rawValue, "no failure was recorded, so no hold")
    }

    func testAfterAFailurePlayPublishersAudioTriesAgainAtOnce() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        audio.startStatusByTarget[recordingURL] = .failed("offline")
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        XCTAssertEqual(engine.snapshot.targetType, TargetType.itemTextTTS.rawValue)
        audio.startStatusByTarget[recordingURL] = nil // back online

        XCTAssertEqual(try engine.replanVoice(itemId: "item-post", retryNow: false).targetType, TargetType.itemTextTTS.rawValue,
                       "without an explicit request the failure still holds")
        XCTAssertEqual(try engine.replanVoice(itemId: "item-post", retryNow: true).targetType, TargetType.transcriptBackedMedia.rawValue)
    }

    func testAVoiceTapWhilePausedStartsPlaying() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")
        _ = try engine.pause()

        try repository.savePublisherAudioChoice(appVoice())
        let reading = try engine.replanVoice(itemId: "item-post", retryNow: false)

        XCTAssertEqual(reading.status, .playing)
        XCTAssertEqual(reading.targetType, TargetType.itemTextTTS.rawValue)
    }

    func testAnotherItemsVoiceIsLeftAlone() throws {
        let repository = repository(map: map())
        let audio = FakePublisherAudioClient()
        let engine = SessionEngine(profile: profile(), repository: repository, audio: audio)
        _ = try engine.startSession(itemId: "item-post")

        let unchanged = try engine.replanVoice(itemId: "another-item", retryNow: true)

        XCTAssertEqual(unchanged.targetType, TargetType.transcriptBackedMedia.rawValue)
        XCTAssertEqual(audio.mediaPlays.count, 1)
    }

    func testTheChoiceIsStoredAndAFreshEnginePlansTheAppsVoice() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("publisher-choice-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("library.sqlite").path
        let store = try SQLiteSessionStore(path: path)
        try store.saveItem(article())
        try store.savePublisherAudio(record(map: map()))
        try store.savePublisherAudioChoice(appVoice())

        let reopened = try SQLiteSessionStore(path: path)
        XCTAssertEqual(try reopened.loadPublisherAudioChoice(itemId: "item-post"), appVoice())
        XCTAssertNotNil(try reopened.loadPublisherAudio(itemId: "item-post")?.textMap, "the recording's record still loads beside the new kind")
        XCTAssertEqual(SQLiteSessionStore.schemaVersion(atPath: path), 5)
        let audio = FakePublisherAudioClient()
        let started = try SessionEngine(profile: profile(), repository: reopened, audio: audio).startSession(itemId: "item-post")
        XCTAssertEqual(started.targetType, TargetType.itemTextTTS.rawValue)
        XCTAssertTrue(audio.mediaPlays.isEmpty)

        try reopened.deletePublisherAudioChoice(itemId: "item-post")
        XCTAssertNil(try reopened.loadPublisherAudioChoice(itemId: "item-post"))
        try reopened.savePublisherAudioChoice(appVoice())
        try reopened.deleteItem(id: "item-post")
        XCTAssertNil(try reopened.loadPublisherAudioChoice(itemId: "item-post"), "deleting the item removes its choice")
    }
}

private func assertClose(_ value: Int?, _ expected: Int, within tolerance: Int, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    guard let value else { return XCTFail("nil, expected \(expected) within \(tolerance). \(message)", file: file, line: line) }
    XCTAssertTrue(abs(value - expected) <= tolerance, "\(value) is not within \(tolerance) of \(expected). \(message)", file: file, line: line)
}

/// Records what the engine hands the player, and lets a test choose how each target's start goes.
private final class FakePublisherAudioClient: AudioPlaybackClient {
    var mediaTimeMs: Int?
    var mediaPlays: [(targetId: String, timeMs: Int)] = []
    var textPlays: [String] = []
    var startStatusByTarget: [String: PlaybackStartStatus] = [:]
    var mediaPlayError: Error?
    private var target: String?

    func prepareSpeechText(_ text: String) throws -> String { SpeechTextNormalizer.normalize(text) }
    func play(targetId: String) throws { target = targetId; textPlays.append(targetId) }
    func play(targetId: String, fromMediaTimeMs mediaTimeMs: Int) throws {
        if let mediaPlayError { throw mediaPlayError }
        target = targetId
        self.mediaTimeMs = mediaTimeMs
        mediaPlays.append((targetId, mediaTimeMs))
    }
    func pause() throws {}
    func stop() throws { target = nil }
    func currentCharOffset() -> Int? { nil }
    func currentRecoveryCharOffset() -> Int? { nil }
    func currentMediaTimeMs() -> Int? { target.flatMap { startStatusByTarget[$0] } == nil || mediaTimeMs != nil ? mediaTimeMs : nil }
    func currentPlaybackDurationMs() -> Int? { 13_000 }
    func currentPlaybackPosition() -> PlaybackPosition? {
        guard let mediaTimeMs, target?.hasPrefix("http") == true else { return nil }
        return PlaybackPosition(targetId: target, mediaTimeMs: mediaTimeMs, durationMs: 13_000, playbackRate: 1, anchorConfidence: .mediaTime)
    }
    func isPlaybackComplete(targetId: String) -> Bool { false }
    func playbackStartStatus(targetId: String) -> PlaybackStartStatus { startStatusByTarget[targetId] ?? .confirmed }
    func isAwaitingRenderedAudio(targetId: String) -> Bool { false }
    func playbackTransportState(targetId: String) -> PlaybackTransportState? { nil }
    func setRemoteCommandHandlingEnabled(_ enabled: Bool) {}
}
