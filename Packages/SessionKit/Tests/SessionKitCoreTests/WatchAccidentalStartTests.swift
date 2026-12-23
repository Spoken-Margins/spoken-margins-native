import XCTest
import SessionKitTestInputs
@testable import SessionKit

/// Accidental Watch Margins (#6707): a complication tap records at once only while something is going on, and a
/// recording that hears no voice at all is thrown away instead of running the battery down.
final class WatchAccidentalStartTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: The complication's one tap

    func testOneTapRecordsWhileTheItemPlays() {
        XCTAssertEqual(WatchOneTapStart.decide(itemIsPlaying: true, itemLoaded: true, sessionRuns: false), .record)
    }

    func testOneTapRecordsWhileASessionRuns() {
        XCTAssertEqual(WatchOneTapStart.decide(itemIsPlaying: false, itemLoaded: false, sessionRuns: true), .record)
        XCTAssertEqual(WatchOneTapStart.decide(itemIsPlaying: false, itemLoaded: true, sessionRuns: true), .record)
    }

    /// The owner's case: an item left paused with a minute of ads to go still shows on the Watch, and must not make a
    /// brush of the complication record.
    func testAPausedItemWithNoSessionOnlyOpensHome() {
        XCTAssertEqual(
            WatchOneTapStart.decide(itemIsPlaying: false, itemLoaded: true, sessionRuns: false),
            .openHome(note: WatchOneTapStart.pausedNote))
    }

    func testNothingLoadedAndNoSessionOnlyOpensHome() {
        XCTAssertEqual(
            WatchOneTapStart.decide(itemIsPlaying: false, itemLoaded: false, sessionRuns: false),
            .openHome(note: WatchOneTapStart.idleNote))
    }

    /// The notes name the button Home actually shows in each case.
    func testTheNotesNameHomesButton() {
        XCTAssertTrue(WatchOneTapStart.idleNote.contains("Record"))
        XCTAssertTrue(WatchOneTapStart.pausedNote.contains(WatchRecordingTarget.episode.words))
    }

    // MARK: No voice since the start

    /// Readings every 125 ms, as the level bars take them, from `from` seconds to `to` seconds after `t0`.
    private func feed(_ silence: inout WatchSilentStart, decibels: Double?, from: Double, to: Double) {
        var at = from
        while at <= to + 0.0001 {
            silence.hear(averagePower: decibels, at: t0.addingTimeInterval(at))
            at += 0.125
        }
    }

    func testAQuietRoomIsThrownAwayAfterTenSeconds() {
        var silence = WatchSilentStart(startedAt: t0)
        feed(&silence, decibels: -50, from: 0.125, to: 9.875)
        XCTAssertFalse(silence.discards(now: t0.addingTimeInterval(9.875)))
        feed(&silence, decibels: -50, from: 10, to: 10)
        XCTAssertTrue(silence.discards(now: t0.addingTimeInterval(10)))
        XCTAssertEqual(silence.loudest, -50)
    }

    func testSpeechKeepsTheRecordingForGood() {
        var silence = WatchSilentStart(startedAt: t0)
        feed(&silence, decibels: -50, from: 0.125, to: 2)
        feed(&silence, decibels: -24, from: 2.125, to: 3) // about a second of speech
        feed(&silence, decibels: -55, from: 3.125, to: 120) // then a long pause to think (#3650)
        XCTAssertTrue(silence.heardVoice)
        XCTAssertFalse(silence.discards(now: t0.addingTimeInterval(120)))
    }

    /// One knock or rustle is not a voice.
    func testABriefNoiseIsNotVoice() {
        var silence = WatchSilentStart(startedAt: t0)
        feed(&silence, decibels: -50, from: 0.125, to: 4)
        feed(&silence, decibels: -15, from: 4.125, to: 4.25) // two loud readings, a quarter second
        feed(&silence, decibels: -50, from: 4.375, to: 10)
        XCTAssertFalse(silence.heardVoice)
        XCTAssertTrue(silence.discards(now: t0.addingTimeInterval(10)))
    }

    func testMissingReadingsAreSilence() {
        var silence = WatchSilentStart(startedAt: t0)
        feed(&silence, decibels: nil, from: 0.125, to: 10)
        feed(&silence, decibels: .nan, from: 10.125, to: 10.125)
        XCTAssertTrue(silence.discards(now: t0.addingTimeInterval(10.125)))
        XCTAssertNil(silence.loudest)
    }

    /// The app was held back with the wrist down, so the Watch can't know what was said meanwhile: keep it.
    func testAGapInTheReadingsKeepsTheRecording() {
        var silence = WatchSilentStart(startedAt: t0)
        feed(&silence, decibels: -50, from: 0.125, to: 2)
        feed(&silence, decibels: -50, from: 30, to: 45)
        XCTAssertTrue(silence.lostTrack)
        XCTAssertFalse(silence.discards(now: t0.addingTimeInterval(45)))
    }

    /// Speech at the threshold counts; just under it doesn't.
    func testTheVoiceThreshold() {
        var at = WatchSilentStart(startedAt: t0)
        feed(&at, decibels: WatchSilentStart.voiceDecibels, from: 0.125, to: 1)
        XCTAssertTrue(at.heardVoice)
        var under = WatchSilentStart(startedAt: t0)
        feed(&under, decibels: WatchSilentStart.voiceDecibels - 0.5, from: 0.125, to: 10)
        XCTAssertFalse(under.heardVoice)
        XCTAssertTrue(under.discards(now: t0.addingTimeInterval(10)))
    }

    // MARK: The Watch app runs this code

    /// Fails if the Watch recorder goes back to recording on every complication tap, or stops judging silent starts.
    func testTheWatchRecorderUsesTheseRules() throws {
        let root = try TestInputs.directory(.appWatchApp).standardizedFileURL
        let source = try String(contentsOf: root.appending(path: "Sources/WatchMarginRecorder.swift"), encoding: .utf8)
        let code = source.split(separator: "\n").map { $0.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first ?? "" }
            .joined(separator: "\n")
        XCTAssertTrue(code.contains("WatchOneTapStart.decide("), "startFromOneTap must ask WatchOneTapStart before recording")
        XCTAssertTrue(code.contains("WatchSilentStart(startedAt:"), "the level poll must judge silent starts")
        XCTAssertTrue(code.contains(".discards(now:"), "the level poll must throw away a silent start")
    }
}
