import Foundation
import SessionKit
import SessionKitPersistence
import XCTest

/// The Transcript card's words for every line-up report (#6800). Each status string `LinkedPageTranscriptMapper` writes
/// has a row, so a new one can't fall through to the wrong words unnoticed.
final class PodcastTranscriptFollowTests: XCTestCase {
    typealias Follow = PodcastTranscriptFollow

    func testKindFromTheStoredTimeline() {
        XCTAssertEqual(Follow.Kind(segmentCount: 0, firstSegmentId: nil), .none)
        XCTAssertEqual(Follow.Kind(segmentCount: 1, firstSegmentId: "transcript-ep-plain-0001"), .untimed)
        XCTAssertEqual(Follow.Kind(segmentCount: 2, firstSegmentId: "transcript-ep-plain-0001"), .timed, "two segments have times")
        XCTAssertEqual(Follow.Kind(segmentCount: 863, firstSegmentId: "linked-page-0001"), .spotChecked)
        XCTAssertEqual(Follow.Kind(segmentCount: 1, firstSegmentId: "linked-page-0001"), .spotChecked)
        XCTAssertEqual(Follow.Kind(segmentCount: 40, firstSegmentId: "seg-0001"), .timed)
        XCTAssertEqual(Follow.Kind(segmentCount: 1, firstSegmentId: "transcript-ep-json-0001"), .timed)
        XCTAssertEqual(Follow.Kind(segmentCount: 3, firstSegmentId: nil), .timed)
    }

    func testEveryMapperStatusOnAnUntimedEpisode() {
        let rows: [(String?, Follow.State)] = [
            (nil, .notLinedUp), // no line-up started in this launch: never "lining up" (#6800 desk)
            ("lining_up", .liningUp),
            ("waiting_for_speech_recognition", .needsSpeechRecognition(fixable: true)),
            ("waiting_for_wifi", .waitingForWiFi),
            ("waiting_for_network", .waitingForWiFi),
            ("no_match: no page holds the first 3 windows", .noMatch),
            ("no_match: no_match(1 of 30 windows); 2 of 30 windows heard words; this launch only", .noMatch),
            ("skipped: no page lined up before", .noMatch),
            ("no_match(3 of 31 windows)", .noMatch),
            ("failed: speech recognition: kAFAssistantErrorDomain 1101", .recognitionFailed),
            ("failed: The network connection was lost.", .failed),
            ("failed: no duration", .failed),
            ("skipped: no page could be read", .failed),
            ("attached: published transcript aligned(31 of 31 windows, 863 sentences)", .liningUp),
            ("skipped: transcript arrived meanwhile", .liningUp),
            ("skipped: has transcript", .notLinedUp),
            ("skipped: no linked page", .notLinedUp),
        ]
        for (status, expected) in rows {
            XCTAssertEqual(Follow.state(kind: .untimed, mapperStatus: status, speech: .authorized), expected, status ?? "nil")
        }
    }

    /// #6800 audit: an untimed transcript saved during a page run ended that run "arrived meanwhile", which reads as
    /// "Lining up", and nothing started the next run. Every outcome a run can end with that reads as lining up on an
    /// untimed episode now starts another run, unless it is a verdict that a reload replaces ("attached:").
    func testEveryRunOutcomeThatReadsAsLiningUpHasARunBehindIt() {
        let outcomes: [(status: String, isVerdict: Bool)] = [
            (PodcastTranscriptFollow.arrivedMeanwhileStatus, false), ("attached: published transcript aligned(31 of 31)", true),
            ("waiting_for_wifi", false), ("waiting_for_network", false), ("waiting_for_speech_recognition", false),
            ("\(PodcastTranscriptFollow.recognitionFailedPrefix)kAFAssistantErrorDomain 1101", false),
            ("failed: timeout", false), ("no_match: x", true), ("skipped: not in the library", true),
            ("skipped: transcript arrived meanwhile", true),
        ]
        for outcome in outcomes {
            let state = PodcastTranscriptFollow.state(kind: .untimed, mapperStatus: outcome.status, speech: .authorized)
            guard state == .liningUp, !outcome.isVerdict else { continue }
            XCTAssertTrue(PodcastTranscriptFollow.runsAgain(isVerdict: false, status: outcome.status, askedWhileRunning: false),
                          "\(outcome.status) reads as lining up, so a run must follow it")
        }
        XCTAssertTrue(PodcastTranscriptFollow.runsAgain(isVerdict: false, status: PodcastTranscriptFollow.arrivedMeanwhileStatus, askedWhileRunning: false))
        XCTAssertTrue(PodcastTranscriptFollow.runsAgain(isVerdict: false, status: "waiting_for_wifi", askedWhileRunning: true),
                      "asked to line up again while running: the new input is lined up once the run ends")
        XCTAssertFalse(PodcastTranscriptFollow.runsAgain(isVerdict: false, status: "waiting_for_wifi", askedWhileRunning: false),
                       "a run waiting on Wi-Fi is not started again in a loop")
        XCTAssertTrue(PodcastTranscriptFollow.runsAgain(isVerdict: true, status: "no_match: x", askedWhileRunning: true),
                      "a request made while the run went wins over its verdict, which was on the old input")
        XCTAssertFalse(PodcastTranscriptFollow.runsAgain(isVerdict: true, status: "no_match: x", askedWhileRunning: false),
                       "a verdict is never run again on its own")
    }

    func testSpeechRecognitionComesFirstWhileUntimed() {
        XCTAssertEqual(Follow.state(kind: .untimed, mapperStatus: nil, speech: .notDetermined), .needsSpeechRecognition(fixable: true))
        XCTAssertEqual(Follow.state(kind: .untimed, mapperStatus: "waiting_for_wifi", speech: .denied), .needsSpeechRecognition(fixable: true))
        XCTAssertEqual(Follow.state(kind: .untimed, mapperStatus: nil, speech: .restricted), .needsSpeechRecognition(fixable: false))
        XCTAssertNil(Follow.State.needsSpeechRecognition(fixable: false).fix, "Screen Time: no button can change it")
        XCTAssertEqual(Follow.State.needsSpeechRecognition(fixable: true).fix, .allowSpeechRecognition)
        XCTAssertEqual(Follow.State.failed.fix, .tryAgain)
    }

    func testTimedAndNoTranscriptIgnoreTheMapper() {
        for status in [nil, "waiting_for_wifi", "no_match(0 of 3 windows)"] as [String?] {
            for speech in [SpeechRecognitionAccessState.authorized, .denied] {
                XCTAssertEqual(Follow.state(kind: .timed, mapperStatus: status, speech: speech), .following(approximate: false))
                XCTAssertEqual(Follow.state(kind: .spotChecked, mapperStatus: status, speech: speech), .following(approximate: true))
                XCTAssertEqual(Follow.state(kind: .none, mapperStatus: status, speech: speech), .noTranscript)
            }
        }
        XCTAssertEqual(Follow.state(kind: .none, mapperStatus: "lining_up", speech: .authorized), .liningUp)
        XCTAssertNil(Follow.State.following(approximate: false).words, "real times: the sentence, no status")
        XCTAssertEqual(Follow.State.following(approximate: true).words, "Timing is approximate")
        XCTAssertTrue(Follow.State.following(approximate: true).showsSentence)
        XCTAssertFalse(Follow.State.liningUp.showsSentence)
    }

    func testVoiceOverGoesToTheWordsOnlyWhenATranscriptStartsFollowing() {
        let approximate = Follow.State.following(approximate: true)
        XCTAssertEqual(Follow.landedWords(from: .liningUp, to: approximate), "Timing is approximate")
        XCTAssertEqual(Follow.landedWords(from: .notLinedUp, to: approximate), "Timing is approximate")
        // Real times draw no status words, so there is nothing to go to.
        XCTAssertNil(Follow.landedWords(from: .liningUp, to: .following(approximate: false)))
        // Once per change: a state that already follows, and a change that doesn't end in following, take nothing.
        XCTAssertNil(Follow.landedWords(from: approximate, to: approximate))
        XCTAssertNil(Follow.landedWords(from: .following(approximate: false), to: approximate))
        XCTAssertNil(Follow.landedWords(from: approximate, to: .liningUp))
        XCTAssertNil(Follow.landedWords(from: .notLinedUp, to: .liningUp))
    }

    func testPlayFromLeadsInOnlyOnSpotCheckedTimes() {
        XCTAssertEqual(Follow.jumpStartMs(segmentStartMs: 760_000, kind: .spotChecked), 758_000)
        XCTAssertEqual(Follow.jumpStartMs(segmentStartMs: 760_000, kind: .timed), 760_000)
        XCTAssertEqual(Follow.jumpStartMs(segmentStartMs: 1_000, kind: .spotChecked), 0)
    }

    func testSegmentStartsFindTheSegmentForACharacterAndATime() {
        let starts = Follow.SegmentStarts(characters: [50, 0, 120], milliseconds: [4_000, 0, 9_000])
        XCTAssertEqual(starts.startMs(atCharacter: 0), 0)
        XCTAssertEqual(starts.startMs(atCharacter: 60), 4_000)
        XCTAssertEqual(starts.startMs(atCharacter: 500), 9_000)
        XCTAssertNil(Follow.SegmentStarts(characters: [10], milliseconds: [0]).startMs(atCharacter: 5))
        XCTAssertEqual(starts.character(atMediaTimeMs: 3_999), 0)
        XCTAssertEqual(starts.character(atMediaTimeMs: 761_000), 120)
        // Before the first segment (intro music) the engine lights the first, so a Margin there is marked on it (#6804).
        XCTAssertEqual(Follow.SegmentStarts(characters: [10], milliseconds: [500]).character(atMediaTimeMs: 100), 10)
        XCTAssertNil(Follow.SegmentStarts(characters: [], milliseconds: []).character(atMediaTimeMs: 100))
    }

    func testOwnMarginIsPlacedByItsTimeNotItsSavedCharacters() {
        let starts = Follow.SegmentStarts(characters: [0, 50, 120], milliseconds: [0, 760_000, 790_000])
        let anchor = Anchor(anchorType: .media, startChar: 0, endChar: 5000, anchorBefore: "", anchorAfter: "", mediaTimeMs: 761_000)
        let note = Interjection(
            id: "ij-001", itemId: "ep", sessionId: "s1", targetType: .item, targetId: "ep", createdAt: Date(), roughPercent: 11,
            anchor: anchor, audioPath: nil, audioStatus: "none", transcriptionStatus: "complete", transcript: "A thought.",
            cleanedTranscript: nil, displayText: nil, status: "active")
        XCTAssertEqual(PlaybackLivePassage.Margin(own: note, itemID: "ep", starts: starts)?.offset, 50)
        XCTAssertNil(PlaybackLivePassage.Margin(own: note, itemID: "other", starts: starts))
    }

    func testStoreReadsKindAndStartsWithoutDecoding() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("follow-\(UUID().uuidString).sqlite").path
        let store = try SQLiteSessionStore(path: path)
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual(try store.transcriptFollowKind(itemId: "ep"), .none)
        XCTAssertNil(try store.transcriptSegmentStarts(itemId: "ep"))
        func save(_ segments: [MediaTimelineSegment]) throws {
            try store.saveTranscriptTimeline(SourceTranscriptTimeline(
                id: "transcript-ep", itemId: "ep", createdAt: Date(),
                timeline: TranscriptTimeline(segments: segments, chapters: [], durationMs: 6_945_000)))
        }
        try save([MediaTimelineSegment(id: "transcript-ep-plain-0001", startMs: 0, endMs: 6_945_000, startChar: 0, endChar: 20, text: "Today. Thanks a lot.")])
        XCTAssertEqual(try store.transcriptFollowKind(itemId: "ep"), .untimed)
        try save([
            MediaTimelineSegment(id: "linked-page-0001", startMs: 1_000, endMs: 3_000, startChar: 0, endChar: 6, text: "Today."),
            MediaTimelineSegment(id: "linked-page-0002", startMs: 3_000, endMs: 5_000, startChar: 7, endChar: 20, text: "Thanks a lot."),
        ])
        XCTAssertEqual(try store.transcriptFollowKind(itemId: "ep"), .spotChecked)
        let starts = try XCTUnwrap(try store.transcriptSegmentStarts(itemId: "ep"))
        XCTAssertEqual(starts.characters, [0, 7])
        XCTAssertEqual(starts.milliseconds, [1_000, 3_000])
        XCTAssertEqual(try store.transcriptFollowKind(itemId: "other"), .none)
    }

    /// The recogniser failing is its own case (#6800 desk): not "these words don't match", retried, and plainly worded.
    func testARecognitionFailureIsNotANoMatch() {
        let state = Follow.state(kind: .untimed, mapperStatus: Follow.recognitionFailedPrefix + "kAFAssistantErrorDomain 1101", speech: .authorized)
        XCTAssertEqual(state, .recognitionFailed)
        XCTAssertEqual(state.fix, .tryAgain)
        XCTAssertNotEqual(state.words, Follow.State.noMatch.words)
        XCTAssertEqual(Follow.State.needsSpeechRecognition(fixable: true).fix, .allowSpeechRecognition)
        XCTAssertNil(Follow.State.needsSpeechRecognition(fixable: false).fix)
        XCTAssertEqual(Follow.State.notLinedUp.fix, .tryAgain)
        XCTAssertNil(Follow.State.liningUp.fix)
    }

    func testRecognitionFailureNeedsEveryWindowSilentAndOneFailed() {
        let empty = TranscriptTimeline(segments: [], chapters: [], durationMs: 100_000)
        let heard = TranscriptTimeline(segments: [MediaTimelineSegment(id: "w", startMs: 10, endMs: 20, text: "hello")], chapters: [], durationMs: 100_000)
        let failed = SpotCheckWindow(startMs: 0, endMs: 30_000, timeline: empty, failure: "kAFAssistantErrorDomain 1101")
        let silent = SpotCheckWindow(startMs: 30_000, endMs: 60_000, timeline: empty)
        let heardWords = SpotCheckWindow(startMs: 60_000, endMs: 90_000, timeline: heard)
        XCTAssertEqual(SpotCheckAligner.recognitionFailure(in: [failed, silent]), "kAFAssistantErrorDomain 1101")
        XCTAssertNil(SpotCheckAligner.recognitionFailure(in: [failed, heardWords]))
        XCTAssertNil(SpotCheckAligner.recognitionFailure(in: [silent]))
        XCTAssertNil(SpotCheckAligner.recognitionFailure(in: []))
    }

    func testCollectWindowsRecordsTheErrorsDomainAndCode() async throws {
        let windows = try await SpotCheckAligner.collectWindows(starts: [0], durationMs: 60_000, stopsTheRun: { _ in false }) { _, _ in
            throw NSError(domain: "kAFAssistantErrorDomain", code: 1101, userInfo: [NSLocalizedDescriptionKey: "private words"])
        }
        XCTAssertEqual(windows.first?.failure, "kAFAssistantErrorDomain 1101")
    }

    func testWordsFixtureAnswersTheNearestWindowShiftedToTheAskedStart() throws {
        let json = #"[{"startMs":240000,"endMs":270000,"words":[{"startMs":240500,"endMs":241000,"text":"Hello"},{"startMs":269900,"endMs":270400,"text":"edge"}]}]"#
        let fixture = try SpotCheckWordsFixture(data: Data(json.utf8))
        let near = fixture.timeline(startMs: 242_000, lengthMs: 30_000, durationMs: 6_944_418)
        XCTAssertEqual(near.segments.map(\.text), ["Hello", "edge"])
        XCTAssertEqual(near.segments.first?.startMs, 242_500)
        XCTAssertTrue(fixture.timeline(startMs: 600_000, lengthMs: 30_000, durationMs: 6_944_418).segments.isEmpty)
    }

    /// #6800 desk: an opened transcript's scene is empty until moved, so an open while nothing of the episode plays drew
    /// no sentences. The opening offset moves it to the playing sentence, the episode's last time, or the top.
    func testAnOpenedTranscriptIsMovedSomewhereReadable() {
        let text = "Today. Thanks a lot. And goodbye."
        let starts = PodcastTranscriptFollow.SegmentStarts(characters: [0, 7, 21], milliseconds: [1_000, 3_000, 9_000])
        var state = PlaybackNowSceneState(text: text)
        XCTAssertTrue(state.isEmpty, "the cause: a scene is drawn only once moved")
        _ = state.move(offset: Follow.openingOffset(playingOffset: nil, starts: nil, mediaTimeMs: nil))
        XCTAssertFalse(state.isEmpty)
        XCTAssertEqual(Follow.openingOffset(playingOffset: 21, starts: starts, mediaTimeMs: 1_500), 21)
        XCTAssertEqual(Follow.openingOffset(playingOffset: nil, starts: starts, mediaTimeMs: 4_000), 7)
        XCTAssertEqual(Follow.openingOffset(playingOffset: nil, starts: starts, mediaTimeMs: 500), 0)
        XCTAssertEqual(Follow.openingOffset(playingOffset: nil, starts: nil, mediaTimeMs: 4_000), 0)
    }

    /// #6800 desk: the transcript opened blank while playing. The cause, and the episode's own chapters placed by time.
    func testTheTranscriptIsSplitByTheEpisodesChaptersNotTheMapsPlaceholders() {
        let text = "Today. Thanks a lot. And goodbye."
        let placeholders = (0..<3).map { Chapter(id: "p\($0)", title: "P\($0)", startChar: $0, endChar: $0 + 1, percent: 0) }
        var broken = PlaybackNowSceneState(text: text, chapters: placeholders)
        _ = broken.move(offset: 21)
        // The cause: a late sentence lands in the last placeholder's one-character scene, so the view drew one letter.
        XCTAssertEqual(broken.shownScene.sentences.map(\.text), ["d"])

        let starts = PodcastTranscriptFollow.SegmentStarts(characters: [0, 7, 21], milliseconds: [1_000, 3_000, 9_000])
        let media = [
            MediaTimelineChapter(id: "b", title: "Second", startMs: 8_000, transcriptSegmentId: ""),
            MediaTimelineChapter(id: "a", title: "First", startMs: 0, transcriptSegmentId: ""),
            MediaTimelineChapter(id: "a2", title: "Same sentence", startMs: 500, transcriptSegmentId: ""),
        ]
        let chapters = Follow.textChapters(mediaChapters: media, starts: starts, textLength: text.count)
        XCTAssertEqual(chapters.map(\.title), ["First", "Second"])
        XCTAssertEqual(chapters.map(\.startChar), [0, 7])
        XCTAssertEqual(chapters.last?.endChar, text.count)
        var fixed = PlaybackNowSceneState(text: text, chapters: chapters)
        _ = fixed.move(offset: 21)
        XCTAssertEqual(fixed.shownScene.sentences.map(\.text).last, "And goodbye.")
        XCTAssertTrue(Follow.textChapters(mediaChapters: media, starts: nil, textLength: text.count).isEmpty)
    }

    // MARK: - Friends' Margins in the transcript (#6804)

    /// Uneven timed captions with a gap (an advert) and starts closer than the engine's 250 ms tolerance.
    private let friendTimeline = [
        (start: 4_000, end: 9_000), (start: 9_000, end: 9_100), (start: 9_200, end: 15_000),
        (start: 21_000, end: 30_000), (start: 30_000, end: 41_000),
    ]
    private var friendSegments: [MediaTimelineSegment] {
        friendTimeline.enumerated().map { index, time in
            MediaTimelineSegment(id: "transcript-ep-\(index)", startMs: time.start, endMs: time.end,
                                 startChar: index * 10, endChar: index * 10 + 9, text: "Sentence.")
        }
    }
    private var friendStarts: Follow.SegmentStarts {
        Follow.SegmentStarts(characters: friendTimeline.indices.map { $0 * 10 }, milliseconds: friendTimeline.map(\.start),
                             endMilliseconds: friendTimeline.map(\.end))
    }

    private func friendPrompt(
        _ id: String = "note", resolution: ImportedAnchorResolution, sender: Int? = nil,
        reveal: ImportedCommentaryRevealMode = .companion, item: String = "ep"
    ) -> ImportedCommentaryPrompt {
        var layer = ImportedCommentaryLayer(
            id: "layer", itemId: item, packageDigest: "digest", packageId: "package",
            itemIdentity: SharedItemIdentity(itemType: .podcast, title: "Episode"),
            importedAt: Date(timeIntervalSince1970: 0), sourceResolutionStatus: .resolved, isEnabled: true)
        layer.revealMode = reveal
        let record = ImportedCommentaryInterjection(
            id: id, layerId: layer.id, packageScopedId: "packet-\(id)", createdAt: Date(timeIntervalSince1970: 0),
            anchorEvidence: PortableAnchorEvidence(anchorType: .media, mediaTimeMs: sender), approvedTranscript: "Words",
            resolution: resolution)
        return ImportedCommentaryPrompt(layer: layer, interjection: record, index: 1, count: 1)
    }

    private func friendMargin(_ prompt: ImportedCommentaryPrompt) -> PlaybackLivePassage.Margin? {
        PlaybackLivePassage.Margin(prompt: prompt, itemID: "ep", starts: friendStarts)
    }

    func testAFriendsMarginIsOnTheSentenceTheEngineLightsWhenItComesIn() {
        let timeline = MediaTimeline(segments: friendSegments, chapters: [], durationMs: 41_000)
        for time in stride(from: 0, through: 45_000, by: 50) {
            let lit = MediaTimelineAnchorResolver.resolve(mediaTimeMs: time, timeline: timeline).startChar
            let margin = friendMargin(friendPrompt(resolution: .init(evidenceClass: .transcriptVerified, localMediaTimeMs: time)))
            XCTAssertEqual(margin?.offset, lit, "at \(time) ms")
        }
    }

    func testAFriendsMarginCarriesItsTimeAndWhetherItIsAGuess() throws {
        let placed = try XCTUnwrap(friendMargin(friendPrompt(resolution: .init(evidenceClass: .transcriptVerified, localMediaTimeMs: 22_000))))
        XCTAssertEqual(placed, .init(id: "shared::layer::note", offset: 30, origin: .shared, mediaTimeMs: 22_000, announcementID: "note"))
        for guess in [friendPrompt(resolution: .init(evidenceClass: .timestampFallback, localMediaTimeMs: 22_000)),
                      friendPrompt(resolution: .init(evidenceClass: .unresolved), sender: 22_000)] {
            let margin = try XCTUnwrap(friendMargin(guess))
            XCTAssertEqual(margin.offset, 30)
            XCTAssertTrue(margin.isApproximate)
        }
    }

    func testNoMarkForAMarginThePlayerWouldNotOfferAtASentence() {
        let time = ImportedAnchorResolution(evidenceClass: .exactEdition, localMediaTimeMs: 22_000)
        XCTAssertNil(friendMargin(friendPrompt(resolution: time, reveal: .fresh)))
        XCTAssertNil(friendMargin(friendPrompt(resolution: time, item: "other")))
        // Placed in text only, and one that plays after the others: neither has a time in this copy.
        XCTAssertNil(friendMargin(friendPrompt(resolution: .init(evidenceClass: .exactEdition, localStartChar: 3))))
        XCTAssertNil(friendMargin(friendPrompt(resolution: .init(evidenceClass: .absentFromRecipientEdition), sender: 22_000)))
        // Untimed: no transcript starts at all.
        XCTAssertNil(PlaybackLivePassage.Margin(prompt: friendPrompt(resolution: time), itemID: "ep",
                                                starts: .init(characters: [], milliseconds: [])))
    }

    func testPlayFromASentenceStartsBeforeTheFriendsMarginOnIt() {
        XCTAssertEqual(Follow.jumpStartMs(segmentStartMs: 9_200, kind: .timed, earliestSharedMs: 9_100), 8_100)
        XCTAssertEqual(Follow.jumpStartMs(segmentStartMs: 9_200, kind: .timed, earliestSharedMs: 14_000), 9_200)
        XCTAssertEqual(Follow.jumpStartMs(segmentStartMs: 760_000, kind: .spotChecked, earliestSharedMs: 760_100), 758_000)
        XCTAssertEqual(Follow.jumpStartMs(segmentStartMs: 4_000, kind: .timed, earliestSharedMs: 500), 0)
    }

    func testAHeardMarginIsOfferedAgainAfterAPlayFromItsSentence() {
        let prompt = friendPrompt(resolution: .init(evidenceClass: .exactEdition, localMediaTimeMs: 9_100))
        var queue = SharedMarginOfferQueue()
        queue.markAnnounced(prompt.id)
        let start = Follow.jumpStartMs(segmentStartMs: 9_200, kind: .timed, earliestSharedMs: 9_100)
        func offer(_ queue: inout SharedMarginOfferQueue) -> ImportedCommentaryPrompt? {
            var before = SessionSnapshot(), after = SessionSnapshot()
            before.itemId = "ep"; after.itemId = "ep"
            before.currentMediaTimeMs = start; after.currentMediaTimeMs = start + 1_500
            return queue.nextOffer(previous: before, current: after, selectedItemID: "ep", canOffer: true, prompts: [prompt])
        }
        XCTAssertNil(offer(&queue))
        queue.markUnannounced([prompt.id])
        XCTAssertEqual(offer(&queue)?.id, "note")
    }

    func testTheStoreReadsSegmentEndsForTheEnginesChoice() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("follow-\(UUID().uuidString).sqlite").path
        let store = try SQLiteSessionStore(path: path)
        defer { try? FileManager.default.removeItem(atPath: path) }
        try store.saveTranscriptTimeline(SourceTranscriptTimeline(
            id: "transcript-ep", itemId: "ep", createdAt: Date(),
            timeline: TranscriptTimeline(segments: friendSegments, chapters: [], durationMs: 41_000)))
        XCTAssertEqual(try store.transcriptSegmentStarts(itemId: "ep"), friendStarts)
    }
}
