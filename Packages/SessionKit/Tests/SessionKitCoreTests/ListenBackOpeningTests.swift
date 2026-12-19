import Foundation
@testable import SessionKit
import XCTest

/// #6498: the week's opening (its first Margin) plays while the rest is made, and the player moves onto the whole week
/// in a silence, never in the middle of a word.
final class ListenBackOpeningTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    /// Monday 8 December 2026, 20:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_796_760_000)

    private func candidate(_ id: String, item: String = "pod", daysAgo: Double, position: Int) -> ListenBackCandidate {
        ListenBackCandidate(
            marginId: id, itemId: item, sourceTitle: item == "pod" ? "Planet Money" : "Hard Fork", placeLine: "21:03",
            position: position, createdAt: now.addingTimeInterval(-daysAgo * 86_400),
            voice: .recorded(durationMs: 10_000, words: "words"), isStarred: false, leadIn: .sourceAudio)
    }

    private func plan(_ count: Int) throws -> ListenBackPlan {
        let candidates = (0..<count).map { candidate("m\($0)", item: $0 < 2 ? "pod" : "fork", daysAgo: Double($0 % 3) + 0.5, position: $0 * 1_000) }
        return try XCTUnwrap(ListenBackPlanner.plan(candidates: candidates, now: now, calendar: calendar))
    }

    // MARK: The split

    func testTheOpeningIsTheOpeningLineAndTheFirstMarginEndingInALongerPause() throws {
        let plan = try plan(4)
        let (split, restStart) = try XCTUnwrap(ListenBackOpening.split(plan))
        let first = plan.stops[0].candidate.marginId
        let second = plan.stops[1].candidate.marginId
        let opening = split.parts[..<restStart]
        let rest = split.parts[restStart...]
        // The opening line, then every part of the first Margin, ending in a one-second pause; nothing of the second.
        XCTAssertNil(opening.first?.marginId)
        XCTAssertEqual(opening.first?.segment, .line(ListenBackPlanner.openingLine(marginCount: 4, sourceCount: 2)))
        XCTAssertTrue(opening.dropFirst().allSatisfy { $0.marginId == first })
        XCTAssertEqual(opening.last?.segment, .gap(ms: ListenBackOpening.handoverGapMs))
        XCTAssertEqual(rest.first?.marginId, second)
        // Only that pause changed: nothing is lost or said twice across the split, and every other part is the plan's.
        XCTAssertEqual(split.parts.count, plan.parts.count)
        for (index, part) in split.parts.enumerated() where index != restStart - 1 {
            XCTAssertEqual(part, plan.parts[index], "part \(index)")
        }
        XCTAssertEqual(split.marginIds, plan.marginIds)
    }

    func testAWeekOfOneMarginIsMadeWhole() throws {
        var one = try plan(4)
        one.stops = Array(one.stops.prefix(1))
        XCTAssertNil(ListenBackOpening.split(one))
    }

    func testAPausedWeekRemadeAtMarginKOpensThroughThatMargin() throws {
        let plan = try plan(5)
        // Picks up at Margin 3 (index 2): the place it starts at must be in the file that plays first.
        let (split, restStart) = try XCTUnwrap(ListenBackOpening.split(plan, throughStop: 2))
        XCTAssertEqual(split.parts[restStart].marginId, plan.stops[3].candidate.marginId)
        XCTAssertTrue(split.parts[..<restStart].contains { $0.marginId == plan.stops[2].candidate.marginId })
        // Picking up at the last Margin leaves no rest: made whole.
        XCTAssertNil(ListenBackOpening.split(plan, throughStop: plan.stops.count - 1))
    }

    // MARK: The handover point

    /// The opening's sound ends at 41.0 s: its last pause is 40.0 s to 41.0 s, then silence.
    private let content = 41_000

    func testAPausedPlayerMovesAtOnceWhereItIs() {
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 12_000, isPlaying: false, rate: 1, contentMs: content), .now(atMs: nil))
    }

    func testAPlayingPlayerMovesInThePauseSoItsLandingStaysInSilence() {
        // The pause's middle is 40.5 s. Within 250 ms of it, the player's ±250 ms landing stays inside 40.0–41.0 s.
        for at in [40_250, 40_500, 40_750] {
            XCTAssertEqual(ListenBackOpening.handover(playheadMs: at, isPlaying: true, rate: 1, contentMs: content), .now(atMs: nil), "\(at)")
        }
        // In a word, or at the pause's start, it waits for the middle.
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 39_000, isPlaying: true, rate: 1, contentMs: content), .wait(ms: 1_500))
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 40_100, isPlaying: true, rate: 1, contentMs: content), .wait(ms: 400))
    }

    func testLatePlayersGoBackToThePauseNeverPastWords() {
        // The pause's last 250 ms, or the silence after it: only silence was heard since, so it plays on from the
        // pause's middle (a longer pause, no words skipped or repeated).
        for at in [40_800, 41_000, 95_000] {
            XCTAssertEqual(ListenBackOpening.handover(playheadMs: at, isPlaying: true, rate: 1, contentMs: content), .now(atMs: 40_500), "\(at)")
        }
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 60_000, isPlaying: false, rate: 1, contentMs: content), .now(atMs: 40_500))
    }

    func testTheWaitIsInRealTimeAtTheListenersSpeed() {
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 37_500, isPlaying: true, rate: 1.5, contentMs: content), .wait(ms: 2_000))
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 37_500, isPlaying: true, rate: 0, contentMs: content), .wait(ms: 3_000))
    }

    func testAnUnknownPlaceLooksAgainSoon() {
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: nil, isPlaying: true, rate: 1, contentMs: content), .wait(ms: 200))
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: nil, isPlaying: false, rate: 1, contentMs: content), .now(atMs: nil))
    }

    func testTheSlackPlusTheSeekToleranceFitsInHalfThePause() {
        // The audit on db41e25: a ±100 ms window with a ±250 ms seek could land 100 ms outside a 500 ms gap.
        let slack = ListenBackOpening.handoverGapMs / 2 - ListenBackOpening.seekToleranceMs
        XCTAssertGreaterThanOrEqual(slack, 0)
        XCTAssertLessThanOrEqual(slack + ListenBackOpening.seekToleranceMs, ListenBackOpening.handoverGapMs / 2)
    }

    // MARK: The history

    func testAnOpeningOnlyWeekSaysSoAndAnOlderHistoryReadsAsWhole() throws {
        let episode = ListenBackHistory.Episode(
            itemId: "w", weekStart: now, weekEnd: now, madeAt: now, marginIds: ["a", "b"], fingerprints: [:], weekTotal: 2,
            sourceCount: 1, durationMs: 90_000, chapterStartsMs: [1_000, Int.max], madeThroughMs: 41_000)
        XCTAssertTrue(episode.isOpeningOnly)
        // A Margin not made yet is never "Margin 2 of 2" while the opening plays.
        XCTAssertEqual(episode.marginNumber(atMs: 40_000), 1)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lb-opening-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try ListenBackHistory(episode: episode).save(to: folder)
        XCTAssertEqual(ListenBackHistory.load(from: folder).episode, episode)

        // A history.json written before #6498 has no `madeThroughMs`: a whole week.
        let file = folder.appendingPathComponent(ListenBackHistory.fileName)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var stored = try XCTUnwrap(json["episode"] as? [String: Any])
        stored.removeValue(forKey: "madeThroughMs")
        json["episode"] = stored
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        XCTAssertEqual(ListenBackHistory.load(from: folder).episode?.isOpeningOnly, false)
    }

    // MARK: The engine moves onto the longer file

    func testTheOpenWeekMovesOntoTheWholeWeekAtTheLivePlace() throws {
        let profile = RuntimeCapabilityProfile(
            id: "week", displayName: "Week", capabilities: ["sync": ["canonical_persistence"], "playback": ["native_media"]])
        let opening = URL(fileURLWithPath: "/tmp/week-2026-12-07-aaaa.m4a").absoluteString
        let whole = URL(fileURLWithPath: "/tmp/week-2026-12-07-bbbb.m4a").absoluteString
        var item = Item(
            id: "listen-back-2026-12-07", title: "Your week", mediaType: ListenBackItem.mediaType, text: "Your week.",
            externalReference: "listen-back-2026-12-07", status: "ready", externalReferenceType: ListenBackItem.referenceType,
            media: ItemMedia(sourceType: .nativeMediaFile, url: opening, durationMs: 41_000, nativeMediaId: "listen-back-audio-w"))
        let repository = InMemorySessionRepository(items: [item.id: item])
        let audio = ContextRecordingAudioClient()
        let engine = SessionEngine(profile: profile, repository: repository, audio: audio)
        _ = try engine.startSession(itemId: item.id)
        XCTAssertEqual(audio.contexts.last??.playbackURL, opening)
        audio.mediaTimeMs = 40_250

        item.media?.url = whole
        item.media?.durationMs = 300_000
        try repository.saveItem(item)
        let moved = try engine.extendGeneratedMedia(item: item)

        // The same target and session, on the longer file, from where the player was.
        XCTAssertEqual(audio.contexts.last??.playbackURL, whole)
        XCTAssertEqual(audio.contexts.last??.durationMs, 300_000)
        XCTAssertEqual(audio.plays.last?.targetId, "listen-back-audio-w")
        XCTAssertEqual(audio.plays.last?.timeMs, 40_250)
        XCTAssertEqual(moved.currentMediaTimeMs, 40_250)

        // A late move goes to the place it names (the opening's last pause), not the live one.
        audio.mediaTimeMs = 95_000
        _ = try engine.extendGeneratedMedia(item: item, atMediaTimeMs: 40_500)
        XCTAssertEqual(audio.plays.last?.timeMs, 40_500)

        // A remake the same day (same item id, a new file, the old one deleted) plays its own file in its new session:
        // the move leaves no override behind.
        let remade = URL(fileURLWithPath: "/tmp/week-2026-12-07-cccc.m4a").absoluteString
        item.media?.url = remade
        try repository.saveItem(item)
        _ = try engine.startSession(itemId: item.id)
        XCTAssertEqual(audio.contexts.last??.playbackURL, remade)
    }

    func testAnotherItemIsLeftAlone() throws {
        let profile = RuntimeCapabilityProfile(
            id: "week", displayName: "Week", capabilities: ["sync": ["canonical_persistence"], "playback": ["native_media"]])
        let episode = Item(
            id: "episode", title: "Episode", mediaType: "audio", text: nil, externalReference: "https://example.com/e.mp3",
            status: "ready", media: ItemMedia(sourceType: .remoteStream, url: "https://example.com/e.mp3", durationMs: 120_000))
        let repository = InMemorySessionRepository(items: [episode.id: episode])
        let audio = ContextRecordingAudioClient()
        let engine = SessionEngine(profile: profile, repository: repository, audio: audio)
        _ = try engine.startSession(itemId: episode.id)
        let plays = audio.plays.count
        var other = episode
        other.media?.url = "file:///tmp/other.m4a"
        _ = try engine.extendGeneratedMedia(item: other)
        XCTAssertEqual(audio.plays.count, plays, "only the week's own record moves the player")
    }
}

private final class ContextRecordingAudioClient: AudioPlaybackClient {
    var contexts: [PlaybackMediaContext?] = []
    var plays: [(targetId: String, timeMs: Int)] = []
    var mediaTimeMs: Int?

    func configureMediaContext(_ context: PlaybackMediaContext?) throws { contexts.append(context) }
    func prepareSpeechText(_ text: String) throws -> String { SpeechTextNormalizer.normalize(text) }
    func play(targetId: String) throws {}
    func play(targetId: String, fromMediaTimeMs mediaTimeMs: Int) throws {
        self.mediaTimeMs = mediaTimeMs
        plays.append((targetId, mediaTimeMs))
    }
    func pause() throws {}
    func stop() throws {}
    func currentCharOffset() -> Int? { nil }
    func currentRecoveryCharOffset() -> Int? { nil }
    func currentMediaTimeMs() -> Int? { mediaTimeMs }
    func currentPlaybackDurationMs() -> Int? { nil }
    func currentPlaybackPosition() -> PlaybackPosition? { nil }
    func isPlaybackComplete(targetId: String) -> Bool { false }
    func playbackStartStatus(targetId: String) -> PlaybackStartStatus { .confirmed }
    func isAwaitingRenderedAudio(targetId: String) -> Bool { false }
    func playbackTransportState(targetId: String) -> PlaybackTransportState? { nil }
    func setRemoteCommandHandlingEnabled(_ enabled: Bool) {}
}
