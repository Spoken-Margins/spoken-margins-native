#if os(macOS) && canImport(AVFoundation)
import AVFoundation
import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitAudio

/// "Play this moment" against real audio (#159): a real episode file through the real `AVPlayer` podcast
/// client, and a real Margin recording decoded by `AVAudioPlayer`. Both muted.
@MainActor
final class RealPlayerMarginMomentTests: XCTestCase {
    func testMarginPlaysWhenPlaybackReachesItAndTheEpisodeResumesAfterwards() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "margin-moment-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let episodeURL = try Self.writeTone(to: directory.appending(path: "episode.caf"), seconds: 8, hz: 220)
        let marginURL = try Self.writeTone(to: directory.appending(path: "ij-001.caf"), seconds: 0.8, hz: 440)

        let client = AVPlayerStreamPlaybackClient()
        try client.setPlaybackVolume(0)
        try client.configureMediaContext(PlaybackMediaContext(
            itemId: "episode", targetType: .transcriptBackedMedia, targetId: "episode-target",
            title: "Test episode", playbackURL: episodeURL.absoluteString, durationMs: 8_000,
            sourceType: .nativeMediaFile
        ))
        defer { try? client.stop() }

        var sourcePlaying = false
        var pausedAtMs: Int?
        var events: [String] = []
        let source = MarginMomentConductor.Source(
            pause: {
                pausedAtMs = client.currentMediaTimeMs()
                try? client.pause()
                sourcePlaying = false
                events.append("source.pause")
            },
            resume: {
                try? client.play(targetId: "episode-target", fromMediaTimeMs: pausedAtMs ?? 0)
                sourcePlaying = true
                events.append("source.resume")
            },
            seek: { mediaTimeMs in
                try? client.play(targetId: "episode-target", fromMediaTimeMs: mediaTimeMs)
                sourcePlaying = true
            }
        )
        let anchor = MarginMomentAnchor(marginId: "ij-001", mediaTimeMs: 2_500)
        let conductor = MarginMomentConductor(
            sequence: MarginMomentSequence(itemId: "episode", target: anchor, otherMargins: [], leadInMs: 1_500),
            source: source,
            voiceURL: { $0 == "ij-001" ? marginURL : nil }
        )
        conductor.voiceVolume = 0
        var unavailable: [String] = []
        conductor.onVoiceUnavailable = { id, reason in unavailable.append("\(id):\(reason)") }

        conductor.start()
        XCTAssertEqual(conductor.sequence.startMediaTimeMs, 1_000)

        var sawVoice = false
        // The episode's own clock while the Margin's voice plays, read from the real player rather than from the
        // flag this test's `pause` closure sets (#1308, ANC-08).
        var clockDuringVoice: (first: Int, last: Int)?
        var clockSamples = 0
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            if conductor.isPlayingVoice {
                sawVoice = true
                let now = try XCTUnwrap(client.currentMediaTimeMs())
                clockDuringVoice = (clockDuringVoice?.first ?? now, now)
                clockSamples += 1
            }
            if sourcePlaying { conductor.observe(mediaTimeMs: client.currentMediaTimeMs()) }
            if conductor.sequence.phase == .listening, (client.currentMediaTimeMs() ?? 0) >= 3_500 { break }
        }

        XCTAssertEqual(unavailable, [])
        XCTAssertTrue(sawVoice, "the Margin's recording never played")
        let clock = try XCTUnwrap(clockDuringVoice)
        // The 0.8 s voice gives about eight readings; one or two would make a still clock trivially true.
        XCTAssertGreaterThanOrEqual(clockSamples, 3, "read the episode's clock only \(clockSamples) times while the Margin played")
        XCTAssertLessThanOrEqual(clock.last - clock.first, 100,
                                 "the episode stays paused while the Margin plays: its clock went from \(clock.first) to \(clock.last) ms")
        XCTAssertEqual(events, ["source.pause", "source.resume"])
        XCTAssertEqual(conductor.sequence.phase, .listening)
        let paused = try XCTUnwrap(pausedAtMs)
        XCTAssertGreaterThanOrEqual(paused, 2_500, "paused at the Margin, not before it")
        XCTAssertLessThan(paused, 3_500)
        XCTAssertGreaterThanOrEqual(client.currentMediaTimeMs() ?? 0, 3_500, "the episode continued after the Margin")
    }

    // MARK: Skim to a Margin, then Skim again during the lead-in (#460)

    /// Skim's stop list picks the Margin and its lead-in; the second press plays the Margin within a second, and the
    /// episode's own clock, read from the real player, moves on afterwards. The parked attempt stranded the source
    /// after the Margin (the 19:08 stall), so the end of this test is the point of it.
    func testASecondSkimDuringTheLeadInPlaysTheMarginAndTheEpisodeClockAdvancesAfterwards() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "skim-stop-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let episodeURL = try Self.writeTone(to: directory.appending(path: "episode.caf"), seconds: 12, hz: 220)
        let marginURL = try Self.writeTone(to: directory.appending(path: "ij-001.caf"), seconds: 0.8, hz: 440)

        let client = AVPlayerStreamPlaybackClient()
        try client.setPlaybackVolume(0)
        try client.configureMediaContext(PlaybackMediaContext(
            itemId: "episode", targetType: .transcriptBackedMedia, targetId: "episode-target",
            title: "Test episode", playbackURL: episodeURL.absoluteString, durationMs: 12_000,
            sourceType: .nativeMediaFile
        ))
        defer { try? client.stop() }
        try client.play(targetId: "episode-target", fromMediaTimeMs: 0)

        // Chapters at 0 and 9 s, a Margin at 6 s: one Skim from the start goes to the Margin, not the chapter.
        let stops = SkimStops(
            chapters: [.chapter(MediaTimelineChapter(id: "c1", title: "One", startMs: 0, transcriptSegmentId: "s1")),
                       .chapter(MediaTimelineChapter(id: "c2", title: "Two", startMs: 9_000, transcriptSegmentId: "s2"))],
            margins: [SkimStop(kind: .margin, id: "ij-001", position: 6_000)])
        let first = try XCTUnwrap(stops.next(playhead: 0))
        XCTAssertEqual(first.stop.id, "ij-001")
        XCTAssertEqual(SkimStopRouting.choose(direction: .forward, stop: first, summaryDestination: nil), .stop(first))

        var pausedAtMs: Int?
        let source = MarginMomentConductor.Source(
            pause: { pausedAtMs = client.currentMediaTimeMs(); try? client.pause() },
            resume: { try? client.play(targetId: "episode-target", fromMediaTimeMs: pausedAtMs ?? 0) },
            seek: { mediaTimeMs in try? client.play(targetId: "episode-target", fromMediaTimeMs: mediaTimeMs) }
        )
        // The model starts the moment with the lead-in the stop list chose (here 3 s, so the Margin is 3 s away).
        let anchor = MarginMomentAnchor(marginId: "ij-001", mediaTimeMs: first.stop.position)
        let conductor = MarginMomentConductor(
            sequence: MarginMomentSequence(itemId: "episode", target: anchor, otherMargins: [], leadInMs: 3_000),
            source: source, voiceURL: { $0 == "ij-001" ? marginURL : nil })
        conductor.voiceVolume = 0
        conductor.start()
        XCTAssertEqual(SkimStopRouting.MomentState(conductor.sequence, positionMs: nil), .leadIn)
        XCTAssertEqual(SkimStopRouting.press(direction: .forward, moment: SkimStopRouting.MomentState(conductor.sequence, positionMs: nil)), .playMarginNow)

        // Let the lead-in run a little, then press Skim again: the Margin plays at once, well before its 6 s.
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let pressedAt = Date()
        conductor.playTargetNow()
        var sawVoice = false
        var voiceStartedAfter: TimeInterval?
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            if conductor.isPlayingVoice, !sawVoice { sawVoice = true; voiceStartedAfter = Date().timeIntervalSince(pressedAt) }
            if conductor.sequence.phase == .listening, (client.currentMediaTimeMs() ?? 0) >= 7_500 { break }
        }
        XCTAssertTrue(sawVoice, "the Margin never played after the second press")
        XCTAssertLessThan(try XCTUnwrap(voiceStartedAfter), 1.0, "the Margin plays within about a second of the second press")
        XCTAssertEqual(conductor.sequence.phase, .listening)
        // The episode was left at the Margin, then carried on past it: the clock moved on after the voice.
        let clockAfter = try XCTUnwrap(client.currentMediaTimeMs())
        XCTAssertGreaterThanOrEqual(clockAfter, 7_500, "the episode clock stalled at \(clockAfter) ms after the Margin")
        // Pressing Skim forward once more goes to the next chapter, with nothing left to play first.
        let after = try XCTUnwrap(stops.next(playhead: clockAfter))
        XCTAssertEqual(after.stop.id, "c2")
    }

    // MARK: Another listener's Margin gets the chime first (#932)

    /// The Timeline's tap path used to start a shared Margin's voice with no chime at all. The chime plays
    /// first, and the voice starts only after it has finished, so the two never overlap.
    func testASharedMarginsChimePlaysBeforeItsVoiceAndNeverOverlapsIt() throws {
        let fixture = try ChimeFixture(chimed: true)
        defer { fixture.cleanUp() }

        fixture.reachTheMargin()
        XCTAssertEqual(fixture.events, ["source.pause", "chime:shared"], "the chime is the first sound; the voice waits for it")
        XCTAssertTrue(fixture.conductor.isPlayingVoice, "the Margin already has the floor during its chime")
        XCTAssertTrue(fixture.conductor.isPlayingChime, "the chime is sounding")

        try fixture.pump(until: { fixture.events.contains("voice:shared") }, "the voice starts after the chime")
        XCTAssertEqual(fixture.events, ["source.pause", "chime:shared", "voice:shared"])
        let chimeSeconds = try AVAudioPlayer(data: SharedMarginCue.doubleChimeWAVData()).duration
        let gap = try XCTUnwrap(fixture.voiceStartedAt).timeIntervalSince(try XCTUnwrap(fixture.chimeStartedAt))
        XCTAssertGreaterThanOrEqual(gap, chimeSeconds, "the voice starts only once the chime is over")

        try fixture.pump(until: { fixture.resumed == 1 }, "the episode resumes when the voice ends")
        XCTAssertEqual(fixture.events.filter { $0.hasPrefix("chime") }.count, 1, "exactly one chime")
        XCTAssertEqual(fixture.conductor.sequence.phase, .listening)
    }

    /// Your own Margins, and a muted layer's, get no chime: the voice starts the moment the Margin is reached.
    func testAMarginThatIsNotChimedStartsItsVoiceStraightAway() throws {
        let fixture = try ChimeFixture(chimed: false)
        defer { fixture.cleanUp() }

        fixture.reachTheMargin()
        XCTAssertEqual(fixture.events, ["source.pause", "voice:shared"])
        try fixture.pump(until: { fixture.resumed == 1 }, "the episode resumes when the voice ends")
        XCTAssertEqual(fixture.events, ["source.pause", "voice:shared", "source.resume"])
    }

    /// #5701: a friend's voice that starts and is skipped a second in is not heard, so the Margin stays new.
    func testAVoiceCutOffBeforeFiveSecondsIsNotHeard() throws {
        let fixture = try ChimeFixture(chimed: false, voiceSeconds: 8)
        defer { fixture.cleanUp() }

        fixture.reachTheMargin()
        XCTAssertEqual(fixture.events, ["source.pause", "voice:shared"])
        fixture.pump(forSeconds: 1)
        fixture.conductor.skipVoice()
        fixture.pump(forSeconds: 0.5)
        XCTAssertEqual(fixture.heard, [], "a second of the voice is not hearing it")
        XCTAssertEqual(fixture.resumed, 1)
    }

    /// A voice shorter than five seconds is heard once it plays to its end, and only once.
    func testAShortVoicePlayedToItsEndIsHeardOnce() throws {
        let fixture = try ChimeFixture(chimed: false)
        defer { fixture.cleanUp() }

        fixture.reachTheMargin()
        XCTAssertEqual(fixture.heard, [], "not heard at its first sound")
        try fixture.pump(until: { fixture.resumed == 1 }, "the episode resumes when the voice ends")
        XCTAssertEqual(fixture.heard, ["shared"])
        fixture.pump(forSeconds: 0.5)
        XCTAssertEqual(fixture.heard, ["shared"], "heard once")
    }

    /// Skip during the chime stops it, never starts the voice, and the episode carries on.
    func testSkippingDuringTheChimeNeverStartsTheVoice() throws {
        let fixture = try ChimeFixture(chimed: true)
        defer { fixture.cleanUp() }

        fixture.reachTheMargin()
        XCTAssertTrue(fixture.conductor.isPlayingChime)
        fixture.conductor.skipVoice()
        XCTAssertEqual(fixture.resumed, 1)
        XCTAssertFalse(fixture.conductor.isPlayingVoice)
        XCTAssertFalse(fixture.conductor.isPlayingChime, "skip stops the chime too")
        fixture.pump(forSeconds: 1)
        XCTAssertEqual(fixture.events, ["source.pause", "chime:shared", "source.resume"], "the voice never started")
        XCTAssertEqual(fixture.conductor.sequence.phase, .listening)
    }

    /// Leaving the moment (another item, a recording) during the chime also keeps the voice from starting.
    func testCancellingDuringTheChimeNeverStartsTheVoice() throws {
        let fixture = try ChimeFixture(chimed: true)
        defer { fixture.cleanUp() }

        fixture.reachTheMargin()
        XCTAssertTrue(fixture.conductor.isPlayingChime)
        fixture.conductor.cancel()
        XCTAssertFalse(fixture.conductor.isPlayingChime, "cancel stops the chime too")
        fixture.pump(forSeconds: 1)
        XCTAssertEqual(fixture.events, ["source.pause", "chime:shared"])
        XCTAssertFalse(fixture.conductor.isPlayingVoice)
    }

    /// Pause during the chime stops the chime and holds the voice; resume starts the voice, once, and marks it started.
    func testPausingDuringTheChimeHoldsTheVoiceUntilResumed() throws {
        let fixture = try ChimeFixture(chimed: true)
        defer { fixture.cleanUp() }

        fixture.reachTheMargin()
        XCTAssertTrue(fixture.conductor.isPlayingChime)
        fixture.conductor.setVoicePaused(true)
        XCTAssertFalse(fixture.conductor.isPlayingChime, "paused means silent: the chime stops with the voice")
        fixture.pump(forSeconds: 1)
        XCTAssertEqual(fixture.events, ["source.pause", "chime:shared"], "paused, so the voice stays silent")
        XCTAssertTrue(fixture.conductor.isVoicePaused)

        fixture.conductor.setVoicePaused(false)
        XCTAssertEqual(fixture.events, ["source.pause", "chime:shared", "voice:shared"])
        XCTAssertFalse(fixture.conductor.isVoicePaused)
        try fixture.pump(until: { fixture.resumed == 1 }, "the episode resumes when the voice ends")
        XCTAssertEqual(fixture.events.filter { $0 == "voice:shared" }.count, 1, "the voice started once")
    }

    // MARK: Review new Margins (#474)

    /// The first lead-in is the only hop. After each voice the episode plays on from where the Margin was, and after the
    /// last one a listener who was further on goes back to their place (owner, 2026-11-06: no teleporting).
    func testAReviewHopsOnlyToTheFirstLeadInThenPlaysOnFromEachMargin() throws {
        let fixture = try ReviewFixture(margins: [("a", 30_000), ("b", 70_000)], returnTo: 500_000, resumes: true)
        defer { fixture.cleanUp() }

        fixture.conductor.start()
        XCTAssertEqual(fixture.events, ["seek:10000"], "the first lead-in starts twenty seconds before the first Margin")
        fixture.reach(30_000)
        XCTAssertEqual(fixture.events, ["seek:10000", "pause", "voice:a"])
        try fixture.pump(until: { fixture.events.last == "resume" }, "the source plays on from a")
        XCTAssertEqual(Array(fixture.events.suffix(2)), ["voice:a", "resume"], "no hop to b's lead-in: the listener asks for that")

        fixture.reach(70_000)
        try fixture.pump(until: { fixture.events.last == "resume" }, "after the last Margin the source goes back and plays on")
        XCTAssertEqual(Array(fixture.events.suffix(3)), ["voice:b", "seek:500000", "resume"])
        XCTAssertEqual(fixture.conductor.sequence.phase, .listening)
    }

    /// Two Margins at the same place both play, one after the other, with the source paused throughout.
    func testAReviewPlaysTwoMarginsAtTheSamePlaceBackToBack() throws {
        let fixture = try ReviewFixture(margins: [("a", 30_000), ("b", 30_000)], returnTo: nil, resumes: false)
        defer { fixture.cleanUp() }

        fixture.conductor.start()
        fixture.reach(30_000)
        try fixture.pump(until: { fixture.events.contains("voice:b") }, "b follows a")
        XCTAssertEqual(fixture.events, ["seek:10000", "pause", "voice:a", "voice:b"], "no resume or seek between the two")
        XCTAssertEqual(fixture.log.resumed, 0)
        try fixture.pump(until: { fixture.conductor.sequence.phase == .listening }, "the review ends")
        XCTAssertEqual(fixture.log.resumed, 1, "after the last Margin the episode plays on from where it is")
    }

    /// A listener who was further on than the Margin is brought back to their place by Stop, paused.
    func testStoppingAReviewBringsBackAListenerWhoWasFurtherOnWithoutPlayingOn() throws {
        let fixture = try ReviewFixture(margins: [("a", 30_000), ("b", 70_000)], returnTo: 500_000, resumes: true)
        defer { fixture.cleanUp() }

        fixture.conductor.start()
        fixture.reach(30_000)
        XCTAssertTrue(fixture.conductor.isPlayingVoice)
        fixture.conductor.stopReview()
        XCTAssertFalse(fixture.conductor.isPlayingVoice)
        XCTAssertEqual(Array(fixture.events.suffix(2)), ["pause", "seek:500000"])
        fixture.pump(forSeconds: 1.2)
        XCTAssertFalse(fixture.events.contains("voice:b"), "nothing else plays after Stop")
        XCTAssertEqual(fixture.log.resumed, 0)
    }

    /// The listener had only just opened the episode: Stop while the Margin speaks leaves them at the Margin, not at 0:02.
    func testStoppingAReviewWhileAMarginSpeaksLeavesAListenerWhoWasBehindWhereTheyAre() throws {
        let fixture = try ReviewFixture(margins: [("a", 30_000), ("b", 70_000)], returnTo: 2_000, resumes: false)
        defer { fixture.cleanUp() }

        fixture.conductor.start()
        fixture.reach(30_000)
        fixture.conductor.stopReview()
        XCTAssertEqual(fixture.events, ["seek:10000", "pause", "voice:a", "pause"], "no seek back to the start")
        XCTAssertEqual(fixture.log.resumed, 0)
    }

    /// Stopping in the first lead-in, before anything has played, undoes the review's own hop.
    func testStoppingAReviewBeforeAnyMarginPlaysUndoesTheHop() throws {
        let fixture = try ReviewFixture(margins: [("a", 30_000)], returnTo: 2_000, resumes: false)
        defer { fixture.cleanUp() }

        fixture.conductor.start()
        fixture.conductor.stopReview()
        XCTAssertEqual(fixture.events, ["seek:10000", "pause", "seek:2000"])
    }

    /// The reported case: the episode just opened, the Margin 38 minutes ahead. After its voice the episode plays on.
    func testTheLastMarginOfAReviewAheadOfTheListenerPlaysOnFromTheMargin() throws {
        let fixture = try ReviewFixture(margins: [("a", 30_000)], returnTo: 2_000, resumes: false)
        defer { fixture.cleanUp() }

        fixture.conductor.start()
        fixture.reach(30_000)
        try fixture.pump(until: { fixture.events.last == "resume" }, "the episode plays on after the Margin")
        XCTAssertEqual(fixture.events, ["seek:10000", "pause", "voice:a", "resume"], "no seek back to the start")
        XCTAssertEqual(fixture.conductor.sequence.phase, .listening)
    }

    /// A Margin whose recording is missing is reported and skipped; the review carries on to the next one.
    func testAReviewSkipsAMarginWhoseRecordingIsMissing() throws {
        let fixture = try ReviewFixture(margins: [("a", 30_000), ("b", 70_000)], returnTo: nil, resumes: false, missing: ["a"])
        defer { fixture.cleanUp() }

        fixture.conductor.start()
        fixture.reach(30_000)
        XCTAssertEqual(fixture.log.unavailable, ["a:recording_missing"])
        XCTAssertEqual(Array(fixture.events.suffix(2)), ["pause", "resume"], "the episode plays on toward b")
        fixture.reach(70_000)
        try fixture.pump(until: { fixture.events.contains("voice:b") }, "b still plays")
    }

    // MARK: Start a minute earlier (#4171)

    /// While a review's Margin speaks: the voice stops without counting as finished, the source goes back a minute and a
    /// run-up further and plays, the review keeps its count, and the same Margin plays again when the episode gets there.
    func testStartingEarlierWhileAMarginSpeaksPlaysItAgainAfterALongerRunUp() throws {
        let fixture = try ReviewFixture(margins: [("a", 90_000), ("b", 200_000)], returnTo: nil, resumes: true)
        defer { fixture.cleanUp() }

        fixture.conductor.start()
        fixture.reach(90_000)
        XCTAssertEqual(fixture.events, ["seek:70000", "pause", "voice:a"])
        XCTAssertTrue(fixture.conductor.isPlayingVoice)
        let plan = try XCTUnwrap(fixture.conductor.sequence.startEarlierPlan(currentMediaTimeMs: 90_200))
        XCTAssertEqual(plan.leadInMs, 80_000, "the review's 20 sec and a minute")

        fixture.conductor.restartLonger(plan)
        XCTAssertFalse(fixture.conductor.isPlayingVoice, "never two voices: the first one stopped")
        XCTAssertEqual(Array(fixture.events.suffix(2)), ["seek:10000", "resume"], "back to the longer run-up, playing")
        XCTAssertEqual(fixture.conductor.sequence.review?.count, 2)
        XCTAssertEqual(fixture.conductor.sequence.target.marginId, "a")
        fixture.pump(forSeconds: 0.6)
        XCTAssertEqual(fixture.log.resumed, 1, "the stopped voice did not finish and move the review on")
        XCTAssertFalse(fixture.events.contains("voice:b"))

        fixture.reach(90_000)
        XCTAssertEqual(Array(fixture.events.suffix(2)), ["pause", "voice:a"], "the same Margin plays again")
    }

    /// In the run-up, the source is already playing: the press only moves it earlier.
    func testStartingEarlierInTheRunUpOnlyMovesTheSource() throws {
        let fixture = try ReviewFixture(margins: [("a", 90_000)], returnTo: nil, resumes: true)
        defer { fixture.cleanUp() }

        fixture.conductor.start()
        fixture.conductor.observe(mediaTimeMs: 75_000)
        let plan = try XCTUnwrap(fixture.conductor.sequence.startEarlierPlan(currentMediaTimeMs: 75_000))
        fixture.conductor.restartLonger(plan)
        XCTAssertEqual(fixture.events, ["seek:70000", "seek:10000"], "no pause and no resume")
        // The next reading after the jump is playback from the new start, and it does not cross the Margin.
        fixture.conductor.observe(mediaTimeMs: 10_400)
        XCTAssertFalse(fixture.events.contains("voice:a"))
        XCTAssertEqual(fixture.conductor.sequence.targetCountdown(currentMediaTimeMs: 10_000), "1:20")
    }

    /// A plan for another Margin (stale by a tick) does nothing.
    func testAPlanForAMarginThatIsNotPlayingOrNextDoesNothing() throws {
        let fixture = try ReviewFixture(margins: [("a", 90_000), ("b", 200_000)], returnTo: nil, resumes: true)
        defer { fixture.cleanUp() }

        fixture.conductor.start()
        let stale = try XCTUnwrap(StartEarlier.plan(for: MarginMomentAnchor(marginId: "b", mediaTimeMs: 200_000), runUpMs: 20_000))
        fixture.conductor.restartLonger(stale)
        XCTAssertEqual(fixture.events, ["seek:70000"])
        XCTAssertEqual(fixture.conductor.sequence.target.marginId, "a")
    }

    @MainActor
    private final class ReviewFixture {
        final class Log {
            var events: [String] = []
            var resumed = 0
            var unavailable: [String] = []
        }

        let conductor: MarginMomentConductor
        let log = Log()
        private let directory: URL

        var events: [String] { log.events }

        init(margins: [(String, Int)], returnTo: Int?, resumes: Bool, missing: Set<String> = []) throws {
            let directory = FileManager.default.temporaryDirectory
                .appending(path: "margin-review-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            self.directory = directory
            var urls: [String: URL] = [:]
            for (id, _) in margins where !missing.contains(id) {
                urls[id] = try RealPlayerMarginMomentTests.writeTone(to: directory.appending(path: "\(id).caf"), seconds: 0.3, hz: 440)
            }
            let log = self.log
            let sequence = try XCTUnwrap(MarginMomentSequence(
                itemId: "episode",
                reviewing: margins.map { MarginMomentAnchor(marginId: $0.0, mediaTimeMs: $0.1) },
                returnToMediaTimeMs: returnTo,
                resumesAtEnd: resumes
            ))
            conductor = MarginMomentConductor(
                sequence: sequence,
                source: .init(
                    pause: { log.events.append("pause") },
                    resume: { log.resumed += 1; log.events.append("resume") },
                    seek: { log.events.append("seek:\($0)") }
                ),
                voiceURL: { urls[$0] }
            )
            conductor.voiceVolume = 0
            conductor.onVoiceStarted = { log.events.append("voice:\($0)") }
            conductor.onVoiceUnavailable = { log.unavailable.append("\($0):\($1)") }
        }

        /// Playback arrives at `mediaTimeMs` over two progress ticks.
        func reach(_ mediaTimeMs: Int) {
            conductor.observe(mediaTimeMs: mediaTimeMs - 200)
            conductor.observe(mediaTimeMs: mediaTimeMs + 200)
        }

        func pump(forSeconds seconds: TimeInterval) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }

        func pump(until condition: () -> Bool, _ what: String, timeout: TimeInterval = 5) throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() {
                guard Date() < deadline else { return XCTFail("timed out waiting until \(what)") }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }

        func cleanUp() {
            conductor.cancel()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// A conductor for one shared Margin at 5 s with real chime and voice players, both silent.
    @MainActor
    private final class ChimeFixture {
        private final class Log {
            var events: [String] = []
            var resumed = 0
            var chimeStartedAt: Date?
            var voiceStartedAt: Date?
            var heard: [String] = []
        }

        let conductor: MarginMomentConductor
        private let directory: URL
        private let log = Log()

        var events: [String] { log.events }
        var resumed: Int { log.resumed }
        var chimeStartedAt: Date? { log.chimeStartedAt }
        var voiceStartedAt: Date? { log.voiceStartedAt }
        var heard: [String] { log.heard }

        init(chimed: Bool, voiceSeconds: Double = 0.8) throws {
            let directory = FileManager.default.temporaryDirectory
                .appending(path: "margin-chime-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let voiceURL = try RealPlayerMarginMomentTests.writeTone(
                to: directory.appending(path: "shared.caf"), seconds: voiceSeconds, hz: 440
            )
            let log = self.log
            self.directory = directory
            conductor = MarginMomentConductor(
                sequence: MarginMomentSequence(
                    itemId: "episode", target: MarginMomentAnchor(marginId: "shared", mediaTimeMs: 5_000), otherMargins: []
                ),
                source: .init(
                    pause: { log.events.append("source.pause") },
                    resume: { log.resumed += 1; log.events.append("source.resume") },
                    seek: { _ in }
                ),
                voiceURL: { _ in voiceURL }
            )
            conductor.voiceVolume = 0
            conductor.chimeVolume = 0
            if chimed { conductor.chimedMarginIds = ["shared"] }
            conductor.onChimeStarted = { log.chimeStartedAt = Date(); log.events.append("chime:\($0)") }
            conductor.onVoiceStarted = { log.voiceStartedAt = Date(); log.events.append("voice:\($0)") }
            conductor.onVoiceHeard = { log.heard.append($0) }
        }

        func reachTheMargin() {
            conductor.start()
            conductor.observe(mediaTimeMs: 4_800)
            conductor.observe(mediaTimeMs: 5_200)
        }

        func pump(forSeconds seconds: TimeInterval) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }

        func pump(until condition: () -> Bool, _ what: String, timeout: TimeInterval = 5) throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() {
                guard Date() < deadline else { return XCTFail("timed out waiting until \(what)") }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
        }

        func cleanUp() {
            conductor.cancel()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    static func writeTone(to url: URL, seconds: Double, hz: Double) throws -> URL {
        let sampleRate = 44_100.0
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(sampleRate * seconds)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for frame in 0..<Int(frames) {
            samples[frame] = Float(0.4 * sin(2 * .pi * hz * Double(frame) / sampleRate))
        }
        try file.write(from: buffer)
        return url
    }
}
#endif
