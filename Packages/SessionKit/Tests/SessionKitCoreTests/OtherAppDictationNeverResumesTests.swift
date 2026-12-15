import Foundation
import XCTest
@testable import SessionKit

/// The guard for #4412's class: another app's dictation must never be interrupted by the interruption hold's fallback
/// resume, whatever its start tone looks like and whether or not the route shows its microphone.
///
/// The owner lost his dictation to this three times (#4412 on build 39, #6018, then TestFlight `d4f4b35` on
/// 2026-12-15). Each fix covered the one shape seen, and the next shape got through: the last one was a start tone
/// with no microphone in the route, which an earlier test even said should resume. So this is a table of every shape a
/// dictation start can take on the session's readings (none may ever take the session back), beside the announcement
/// shapes #1434 needs (each must still resume). Loosening the hold for a new case has to keep every row.
/// `scripts/tests/test_no_automatic_resume_paths.py` keeps the hold the only fallback resume in the app.
@MainActor
final class OtherAppDictationNeverResumesTests: XCTestCase {
    private typealias Reading = InterruptionBackgroundHold.OtherAudio

    private static let quiet = Reading(isPlaying: false, secondaryShouldBeSilenced: false)
    private static let tone = Reading(isPlaying: true, secondaryShouldBeSilenced: true)
    private static let toneOnly = Reading(isPlaying: true, secondaryShouldBeSilenced: false)
    private static let hintOnly = Reading(isPlaying: false, secondaryShouldBeSilenced: true)
    private static let microphone = Reading(isPlaying: false, secondaryShouldBeSilenced: false, otherAppHoldsMicrophone: true)
    private static let toneWithMicrophone = Reading(isPlaying: true, secondaryShouldBeSilenced: true, otherAppHoldsMicrophone: true)

    /// One reading per 0.5 s poll, from the first poll after the interruption began.
    private static func polls(_ reading: Reading, _ count: Int) -> [Reading] { Array(repeating: reading, count: count) }

    func testNoShapeOfADictationStartEverTakesTheSessionBack() async {
        let dictation: [(String, [Reading])] = [
            ("silent microphone, nothing in the route", Self.polls(Self.quiet, 40)),
            ("silent microphone through a headset", Self.polls(Self.microphone, 40)),
            ("start tone, then the phone's own microphone", [Self.tone] + Self.polls(Self.quiet, 40)),
            ("start tone read as audio only", [Self.toneOnly] + Self.polls(Self.quiet, 40)),
            ("start tone read as the silence hint only", [Self.hintOnly] + Self.polls(Self.quiet, 40)),
            ("start tone caught by two polls", Self.polls(Self.tone, 2) + Self.polls(Self.quiet, 40)),
            ("start tone through a headset", [Self.toneWithMicrophone] + Self.polls(Self.microphone, 40)),
            ("start tone, a stop tone 1 s later", [Self.tone, Self.quiet, Self.tone] + Self.polls(Self.quiet, 40)),
            (
                "start tone, 6 s dictating through a headset, then done",
                [Self.toneWithMicrophone] + Self.polls(Self.microphone, 12) + Self.polls(Self.quiet, 20)
            ),
            (
                "tone, a pause, a second tone, never 1 s unbroken",
                [Self.tone, Self.tone, Self.quiet, Self.tone, Self.tone] + Self.polls(Self.quiet, 30)
            ),
        ]
        for (shape, readings) in dictation {
            let result = run(readings)
            XCTAssertEqual(result.activations, 0, "\(shape): taking the session back stops the other app's dictation")
            XCTAssertEqual(result.resumes, 0, "\(shape)")
        }
    }

    func testAnnouncementsThatNeverReportAnEndStillResume() async {
        // #1434: a message read out through AirPods. iOS sends no end, so the hold resumes once it is over.
        let announcements: [(String, [Reading])] = [
            ("a short message, three polls (1 s)", Self.polls(Self.tone, 3) + Self.polls(Self.quiet, 6)),
            ("a long message", Self.polls(Self.tone, 8) + Self.polls(Self.quiet, 6)),
            ("read out with the hint off", Self.polls(Self.toneOnly, 4) + Self.polls(Self.quiet, 6)),
            (
                "a message that waits for a spoken reply",
                Self.polls(Self.tone, 4) + Self.polls(Self.microphone, 6) + Self.polls(Self.quiet, 6)
            ),
        ]
        for (shape, readings) in announcements {
            let result = run(readings)
            XCTAssertEqual(result.resumes, 1, "\(shape)")
            XCTAssertEqual(result.activations, 1, "\(shape)")
        }
    }

    func testAtTheAppsOwnPollRateAnySoundOfOneAndAQuarterSecondsCounts() async {
        // The app polls every 0.25 s, so a 1.25 s message always spans 1 s of readings, however it lines up.
        let fiveReadings = Self.polls(Self.tone, 5) + Self.polls(Self.quiet, 12)
        XCTAssertEqual(run(fiveReadings, every: 0.25).resumes, 1)
        let tone = Self.polls(Self.tone, 3) + Self.polls(Self.quiet, 80)
        XCTAssertEqual(run(tone, every: 0.25).activations, 0, "a 0.5 to 0.75 s tone never counts")
    }

    func testALatePollDoesNotJoinTwoBlipsIntoOneLongSound() async {
        // A start tone, then the app's timer runs 2 s late and catches a stop tone: two blips, not a 2 s sound.
        var gaps: [TimeInterval] = [0.5, 2.0, 0.5]
        gaps += Array(repeating: 0.5, count: 30)
        let readings = [Self.tone, Self.tone, Self.quiet] + Self.polls(Self.quiet, 30)
        let result = run(readings, gaps: gaps)
        XCTAssertEqual(result.activations, 0)
    }

    /// Plays `readings` into a fresh hold, one per poll, and counts what it did.
    private func run(
        _ readings: [Reading],
        every poll: TimeInterval = 0.5,
        gaps: [TimeInterval]? = nil
    ) -> (resumes: Int, activations: Int) {
        var now = Date(timeIntervalSince1970: 50_000)
        var pending: [(due: Date, work: @MainActor () -> Void)] = []
        var current = Self.quiet
        var activations = 0
        var resumes = 0
        let hold = InterruptionBackgroundHold(
            begin: { _, _ in {} },
            record: { _, _ in },
            now: { now },
            otherAudioWatch: .init(
                probe: { current },
                activate: {
                    activations += 1
                    return nil
                },
                pollInterval: poll
            ),
            schedule: { delay, work in pending.append((now.addingTimeInterval(delay), work)) }
        )
        hold.interruptionBegan(resumeWhenOtherAudioStops: { resumes += 1 })
        for (index, reading) in readings.enumerated() {
            current = reading
            now = now.addingTimeInterval(gaps?[index] ?? poll)
            while let index = pending.firstIndex(where: { $0.due <= now }) {
                pending.remove(at: index).work()
            }
        }
        return (resumes, activations)
    }
}
