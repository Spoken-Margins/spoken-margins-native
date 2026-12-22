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

    func testTheOpeningIsTheOpeningLineAndTheFirstMarginWholly() throws {
        let plan = try plan(4)
        let split = try XCTUnwrap(ListenBackOpening.splitIndex(of: plan))
        let first = plan.stops[0].candidate.marginId
        let second = plan.stops[1].candidate.marginId
        let opening = plan.parts[..<split]
        let rest = plan.parts[split...]
        // The opening line, then every part of the first Margin, ending in its silence; nothing of the second.
        XCTAssertNil(opening.first?.marginId)
        XCTAssertEqual(opening.first?.segment, .line(ListenBackPlanner.openingLine(marginCount: 4, sourceCount: 2)))
        XCTAssertTrue(opening.dropFirst().allSatisfy { $0.marginId == first })
        XCTAssertEqual(opening.last?.segment, .gap(ms: ListenBackPlanner.gapMs))
        XCTAssertEqual(rest.first?.marginId, second)
        // Nothing is lost or said twice across the split.
        XCTAssertEqual(Array(opening) + Array(rest), plan.parts)
    }

    func testAWeekOfOneMarginIsMadeWhole() throws {
        let plan = try plan(4)
        var one = plan
        one.stops = Array(plan.stops.prefix(1))
        XCTAssertNil(ListenBackOpening.splitIndex(of: one))
    }

    func testAPausedWeekRemadeAtMarginKOpensThroughThatMargin() throws {
        let plan = try plan(5)
        // Picks up at Margin 3 (index 2): the place it starts at must be in the file that plays first.
        let split = try XCTUnwrap(ListenBackOpening.splitIndex(of: plan, throughStop: 2))
        XCTAssertEqual(plan.parts[split].marginId, plan.stops[3].candidate.marginId)
        XCTAssertTrue(plan.parts[..<split].contains { $0.marginId == plan.stops[2].candidate.marginId })
        // Picking up at the last Margin leaves no rest: made whole.
        XCTAssertNil(ListenBackOpening.splitIndex(of: plan, throughStop: plan.stops.count - 1))
    }

    // MARK: The handover point

    /// The opening's one silence: the 500 ms gap that ends its Margin, 40.0 s to 40.5 s.
    private let quiet = [40_000..<40_500]

    func testAPausedPlayerMovesAtOnce() {
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 12_000, isPlaying: false, rate: 1, quietRangesMs: quiet), .now)
    }

    func testAPlayingPlayerMovesOnlyNearTheMiddleOfTheSilence() {
        // The middle is 40.25 s: within 100 ms of it, the player's ±250 ms landing stays in the silence.
        for at in [40_150, 40_250, 40_350] {
            XCTAssertEqual(ListenBackOpening.handover(playheadMs: at, isPlaying: true, rate: 1, quietRangesMs: quiet), .now, "\(at)")
        }
        // In a word, or at the silence's edges, it waits.
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 39_000, isPlaying: true, rate: 1, quietRangesMs: quiet), .wait(ms: 1_250))
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 40_050, isPlaying: true, rate: 1, quietRangesMs: quiet), .wait(ms: 200))
        // Past the middle of the opening's last silence only silence follows (its trailing silence): it moves at once.
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 40_400, isPlaying: true, rate: 1, quietRangesMs: quiet), .now)
    }

    /// Design update on #6498 (2026-12-19): the opening ends in a one-second pause and up to two minutes of silence, and
    /// the week never pauses. A late rest moves the player from anywhere in that silence to the pause's middle.
    func testTheEndingPauseIsASecondAndALateMoveLandsAtItsMiddle() {
        XCTAssertEqual(ListenBackOpening.endingPauseMs, 2 * ListenBackPlanner.gapMs)
        XCTAssertEqual(ListenBackOpening.trailingSilenceMs, 120_000)
        let ending = [10_000..<10_500, 40_000..<41_000]
        for at in [40_400, 40_500, 40_900, 41_000, 41_001, 100_000, 161_000] {
            XCTAssertEqual(ListenBackOpening.handover(playheadMs: at, isPlaying: true, rate: 1, quietRangesMs: ending), .now, "\(at)")
            XCTAssertEqual(ListenBackOpening.landingMs(playheadMs: at, quietRangesMs: ending), 40_500, "\(at)")
        }
        // Before the pause's middle it waits for it; an earlier gap past its own safe point is never a late move.
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 40_000, isPlaying: true, rate: 1, quietRangesMs: ending), .wait(ms: 500))
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 10_400, isPlaying: true, rate: 1, quietRangesMs: ending), .wait(ms: 30_100))
        // The landing's tolerance stays inside the pause.
        XCTAssertGreaterThanOrEqual(40_500 - ListenBackOpening.seekToleranceMs, 40_000)
        XCTAssertLessThanOrEqual(40_500 + ListenBackOpening.seekToleranceMs, 41_000)
    }

    /// Audit on 68531f0: a week left in the opening's silence kept the place there (about 70 s in), which is past the
    /// start of Margin 2 in the whole week, so ▶ skipped it. The kept place is where the whole week goes on.
    func testAWeekLeftInTheOpeningsSilenceKeepsThePlaceWhereTheWeekGoesOn() {
        let quiet = [10_000..<10_500, 40_000..<41_000]
        for at in [41_000, 41_001, 70_000, 161_000] {
            XCTAssertEqual(ListenBackOpening.keptPlaceMs(playheadMs: at, openingEndMs: 41_000, quietRangesMs: quiet), 40_500, "\(at)")
        }
        // Before the silence the place is the same in both files and is kept as it is.
        for at in [5_000, 10_250, 40_400, 40_999] {
            XCTAssertEqual(ListenBackOpening.keptPlaceMs(playheadMs: at, openingEndMs: 41_000, quietRangesMs: quiet), at, "\(at)")
        }
        // Silences unknown: the opening's end. Not an opening: the live place.
        XCTAssertEqual(ListenBackOpening.keptPlaceMs(playheadMs: 70_000, openingEndMs: 41_000, quietRangesMs: []), 41_000)
        XCTAssertEqual(ListenBackOpening.keptPlaceMs(playheadMs: 70_000, openingEndMs: nil, quietRangesMs: quiet), 70_000)
    }

    func testTheWaitIsInRealTimeAtTheListenersSpeed() {
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 37_250, isPlaying: true, rate: 1.5, quietRangesMs: quiet), .wait(ms: 2_000))
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 37_250, isPlaying: true, rate: 0, quietRangesMs: quiet), .wait(ms: 3_000))
    }

    func testTheEarliestSilenceAheadIsTheOneAimedAt() {
        let two = [70_000..<70_500, 30_000..<30_500]
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 10_000, isPlaying: true, rate: 1, quietRangesMs: two), .wait(ms: 20_250))
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 31_000, isPlaying: true, rate: 1, quietRangesMs: two), .wait(ms: 39_250))
    }

    func testAnUnknownPlaceLooksAgainSoonAndNoSilenceMeansNone() {
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: nil, isPlaying: true, rate: 1, quietRangesMs: quiet), .wait(ms: 200))
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 5_000, isPlaying: true, rate: 1, quietRangesMs: []), .noneLeft)
    }

    func testAShortSilenceIsAimedAtItsMiddle() {
        // A 200 ms silence: aim at 100 ms in, with 100 ms either side.
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 1_100, isPlaying: true, rate: 1, quietRangesMs: [1_000..<1_200]), .now)
        XCTAssertEqual(ListenBackOpening.handover(playheadMs: 900, isPlaying: true, rate: 1, quietRangesMs: [1_000..<1_200]), .wait(ms: 200))
    }

    func testTheMoveLandsInTheMiddleOfTheSilenceNotAtTheLivePlace() {
        // The live place may be 100 ms off the middle; with the player's 250 ms tolerance, sending it there could land
        // 350 ms away, past a 500 ms silence's edge (audit on db41e25). The middle keeps every landing in the silence.
        for at in [40_000, 40_150, 40_350, 40_500] {
            let landing = ListenBackOpening.landingMs(playheadMs: at, quietRangesMs: quiet)
            XCTAssertEqual(landing, 40_250, "\(at)")
        }
        let gap = 0..<ListenBackPlanner.gapMs
        let aim = ListenBackOpening.landingMs(playheadMs: 100, quietRangesMs: [gap])
        XCTAssertEqual(aim.map { $0 - ListenBackOpening.seekToleranceMs }, gap.lowerBound)
        XCTAssertEqual(aim.map { $0 + ListenBackOpening.seekToleranceMs }, gap.upperBound)
        // Run out past the file's end: the last silence. In a word, or with no place: the live place (nil).
        XCTAssertEqual(ListenBackOpening.landingMs(playheadMs: 40_700, quietRangesMs: [10_000..<10_500] + quiet), 40_250)
        XCTAssertNil(ListenBackOpening.landingMs(playheadMs: 12_000, quietRangesMs: [10_000..<10_500] + quiet))
        XCTAssertNil(ListenBackOpening.landingMs(playheadMs: nil, quietRangesMs: quiet))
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

        // A remake the same day (same item id, a new file, the old one deleted) plays its own file in its new session:
        // the move leaves no override behind.
        let remade = URL(fileURLWithPath: "/tmp/week-2026-12-07-cccc.m4a").absoluteString
        item.media?.url = remade
        try repository.saveItem(item)
        _ = try engine.startSession(itemId: item.id)
        XCTAssertEqual(audio.contexts.last??.playbackURL, remade)
    }

    func testTheMoveSendsThePlayerToTheLandingNotTheLivePlace() throws {
        let (opening, engine, audio, repository) = try openWeek(file: "week-2026-12-07-aaaa-opening.m4a", durationMs: 41_000)
        var item = opening
        audio.mediaTimeMs = 40_350
        item.media?.url = URL(fileURLWithPath: "/tmp/week-2026-12-07-bbbb.m4a").absoluteString
        item.media?.durationMs = 300_000
        try repository.saveItem(item)
        let moved = try engine.extendGeneratedMedia(item: item, atMediaTimeMs: 40_250)
        XCTAssertEqual(audio.plays.last?.timeMs, 40_250)
        XCTAssertEqual(moved.currentMediaTimeMs, 40_250)
    }

    // MARK: The opening's end is not the week's end (audit on db41e25)

    func testTheOpeningsFileSaysSoByItsName() {
        let monday = Date(timeIntervalSince1970: 1_796_947_200)
        let name = ListenBackItem.audioFileName(weekStart: monday, token: "aaaa", opening: true, calendar: calendar)
        XCTAssertTrue(name.hasPrefix("week-") && name.hasSuffix(".m4a"), name)
        func item(_ file: String, mediaType: String = ListenBackItem.mediaType) -> Item {
            Item(id: "listen-back-2026-12-07", title: "Your week", mediaType: mediaType, text: nil, externalReference: "w",
                 status: "ready", media: ItemMedia(sourceType: .nativeMediaFile, url: URL(fileURLWithPath: "/tmp/\(file)").absoluteString))
        }
        XCTAssertTrue(ListenBackItem.isOpening(item(name)))
        XCTAssertFalse(ListenBackItem.isOpening(item(ListenBackItem.audioFileName(weekStart: monday, token: "aaaa", calendar: calendar))))
        XCTAssertFalse(ListenBackItem.isOpening(item(name, mediaType: "audio")))
    }

    func testAPlayWhileHeldInTheOpeningsLastSilenceNeverFinishesTheWeek() throws {
        // Held 250 ms before the opening's end; the listener taps Play. The last-instant rule used to finish the item
        // there: "That's your week" after one Margin, and Replay played it again.
        let (opening, engine, audio, repository) = try openWeek(file: "week-2026-12-07-aaaa-opening.m4a", durationMs: 41_000)
        audio.mediaTimeMs = 40_750
        _ = try engine.pause()
        let resumed = try engine.resumePlayback()
        XCTAssertNotEqual(resumed.phase, .finished)
        XCTAssertEqual(audio.plays.last?.timeMs, 40_750)

        // It plays out to the file's end: held there, at the end, not finished.
        audio.mediaTimeMs = 41_000
        audio.complete = true
        let ended = try engine.syncPlaybackProgress()
        XCTAssertNotEqual(ended.phase, .finished)
        XCTAssertEqual(ended.status, .paused)
        XCTAssertEqual(ended.currentMediaTimeMs, 41_000)
        // Nor is the item counted as listened to at 99% of its opening.
        XCTAssertNil(try repository.loadItem(id: opening.id).sourceCompletedAt)
    }

    func testTheWholeWeeksEndStillFinishesIt() throws {
        let (_, engine, audio, _) = try openWeek(file: "week-2026-12-07-bbbb.m4a", durationMs: 41_000)
        audio.mediaTimeMs = 40_750
        _ = try engine.pause()
        XCTAssertEqual(try engine.resumePlayback().phase, .finished)
    }

    func testAMoveThatFailsLeavesTheOpeningsRecordSoItsEndIsNotTheWeeksEnd() throws {
        let (opening, engine, audio, repository) = try openWeek(file: "week-2026-12-07-aaaa-opening.m4a", durationMs: 41_000)
        var item = opening
        audio.mediaTimeMs = 40_250
        item.media?.url = URL(fileURLWithPath: "/tmp/week-2026-12-07-bbbb.m4a").absoluteString
        item.media?.durationMs = 300_000
        try repository.saveItem(item)
        audio.failPlays = true
        XCTAssertThrowsError(try engine.extendGeneratedMedia(item: item, atMediaTimeMs: 40_250))
        audio.failPlays = false
        // The player is still on the opening's file, and its end must not read as the week heard.
        audio.complete = true
        XCTAssertNotEqual(try engine.syncPlaybackProgress().phase, .finished)
    }

    private func openWeek(file: String, durationMs: Int) throws
        -> (Item, SessionEngine, ContextRecordingAudioClient, InMemorySessionRepository) {
        let profile = RuntimeCapabilityProfile(
            id: "week", displayName: "Week", capabilities: ["sync": ["canonical_persistence"], "playback": ["native_media"]])
        let item = Item(
            id: "listen-back-2026-12-07", title: "Your week", mediaType: ListenBackItem.mediaType, text: "Your week.",
            externalReference: "listen-back-2026-12-07", status: "ready", externalReferenceType: ListenBackItem.referenceType,
            media: ItemMedia(sourceType: .nativeMediaFile, url: URL(fileURLWithPath: "/tmp/\(file)").absoluteString,
                             durationMs: durationMs, nativeMediaId: "listen-back-audio-w"))
        let repository = InMemorySessionRepository(items: [item.id: item])
        let audio = ContextRecordingAudioClient()
        let engine = SessionEngine(profile: profile, repository: repository, audio: audio)
        _ = try engine.startSession(itemId: item.id)
        return (item, engine, audio, repository)
    }

    /// Audit on a513a72: the listener leaves the week in its opening's silence (70 s in; the ending pause's middle is
    /// 40.5 s), the rest is made while another item plays, and ▶ resumes the week. It must start at the pause's middle,
    /// not 70 s into the whole week, which is partway into Margin 2.
    func testAWeekLeftInItsOpeningsSilenceResumesWhereTheWholeWeekGoesOn() throws {
        let (opening, engine, audio, repository) = try openWeek(file: "week-2026-12-07-aaaa-opening.m4a", durationMs: 161_000)
        audio.mediaTimeMs = 70_000
        let weekSession = try XCTUnwrap(try engine.syncPlaybackProgress().sessionId)
        // Leaves for another item.
        let other = Item(
            id: "episode", title: "Episode", mediaType: "audio", text: nil, externalReference: "https://example.com/e.mp3",
            status: "ready", media: ItemMedia(sourceType: .nativeMediaFile, url: "file:///tmp/episode.m4a", durationMs: 600_000))
        try repository.saveItem(other)
        _ = try engine.endSession() // as the app's `startNewSession` ends the week's session first
        _ = try engine.startSession(itemId: other.id)
        // The rest is made: the week's item names the whole week, and its place is moved back.
        var whole = opening
        whole.media?.url = URL(fileURLWithPath: "/tmp/week-2026-12-07-bbbb.m4a").absoluteString
        whole.media?.durationMs = 300_000
        try repository.saveItem(whole)
        try engine.pullBackGeneratedMediaPlace(sessionId: weekSession, toMediaTimeMs: 40_500)
        // ▶ on the week: the app's start resumes its saved session (`PlayRule.startAction`, then `resumeSession`).
        guard case .resume(let session) = PlayRule.startAction(sessions: try repository.loadSessions(itemId: whole.id), addedAgainAt: nil) else {
            return XCTFail("the week's session should resume")
        }
        _ = try engine.inspectSession(sessionId: session.id)
        let resumed = try engine.resumePlayback()
        XCTAssertEqual(audio.contexts.last??.playbackURL, whole.media?.url)
        XCTAssertEqual(audio.plays.last?.timeMs, 40_500)
        XCTAssertEqual(resumed.currentMediaTimeMs, 40_500)
    }

    func testPullingBackLeavesTheSessionInThePlayerAnEarlierPlaceAndOtherItemsAlone() throws {
        let other = Item(
            id: "episode", title: "Episode", mediaType: "audio", text: nil, externalReference: "https://example.com/e.mp3",
            status: "ready", media: ItemMedia(sourceType: .nativeMediaFile, url: "file:///tmp/episode.m4a", durationMs: 600_000))
        // The week in the player: the player's to move.
        do {
            let (opening, engine, audio, repository) = try openWeek(file: "week-2026-12-07-aaaa-opening.m4a", durationMs: 161_000)
            audio.mediaTimeMs = 70_000
            let weekSession = try XCTUnwrap(try engine.syncPlaybackProgress().sessionId)
            try engine.pullBackGeneratedMediaPlace(sessionId: weekSession, toMediaTimeMs: 40_500)
            XCTAssertEqual(try repository.loadSessions(itemId: opening.id).first?.position.mediaTimeMs, 70_000)
            // Another item's session is never moved.
            try repository.saveItem(other)
            audio.mediaTimeMs = 0
            let episodeSession = try XCTUnwrap(try engine.startSession(itemId: other.id).sessionId)
            audio.mediaTimeMs = 90_000
            _ = try engine.syncPlaybackProgress()
            _ = try engine.startSession(itemId: opening.id)
            try engine.pullBackGeneratedMediaPlace(sessionId: episodeSession, toMediaTimeMs: 40_500)
            XCTAssertEqual(try repository.loadSession(id: episodeSession)?.position.mediaTimeMs, 90_000)
        }
        // Left before the silence: the place is the same in both files and stays.
        do {
            let (_, engine, audio, repository) = try openWeek(file: "week-2026-12-07-aaaa-opening.m4a", durationMs: 161_000)
            audio.mediaTimeMs = 20_000
            let weekSession = try XCTUnwrap(try engine.syncPlaybackProgress().sessionId)
            try repository.saveItem(other)
            _ = try engine.startSession(itemId: other.id)
            try engine.pullBackGeneratedMediaPlace(sessionId: weekSession, toMediaTimeMs: 40_500)
            XCTAssertEqual(try repository.loadSession(id: weekSession)?.position.mediaTimeMs, 20_000)
        }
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
    var complete = false
    var failPlays = false
    struct Refused: Error {}

    func configureMediaContext(_ context: PlaybackMediaContext?) throws { contexts.append(context) }
    func prepareSpeechText(_ text: String) throws -> String { SpeechTextNormalizer.normalize(text) }
    func play(targetId: String) throws {}
    func play(targetId: String, fromMediaTimeMs mediaTimeMs: Int) throws {
        if failPlays { throw Refused() }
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
    func isPlaybackComplete(targetId: String) -> Bool { complete }
    func playbackStartStatus(targetId: String) -> PlaybackStartStatus { .confirmed }
    func isAwaitingRenderedAudio(targetId: String) -> Bool { false }
    func playbackTransportState(targetId: String) -> PlaybackTransportState? { nil }
    func setRemoteCommandHandlingEnabled(_ enabled: Bool) {}
}
