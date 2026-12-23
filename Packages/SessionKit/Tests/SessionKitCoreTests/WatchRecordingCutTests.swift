import Foundation
import XCTest
import SessionKitTestInputs
@testable import SessionKit

/// #6434: a spoken Margin on the Watch lost its end without a word when the wrist went down, or a call or Siri took the
/// microphone. The recorder was never told: the screen kept saying "Recording", and Stop later filed the shorter take.
/// An app ended mid-recording left a file with no index, which launch adoption sent to the phone as a Margin that
/// won't play. These tests cover the rules in `WatchRecordingCut` and adoption, and check the Watch app wires them.
final class WatchRecordingCutTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: What closes the take

    func testACallSiriOrTheRecorderStoppingClosesARunningTake() {
        let table: [(WatchRecordingCut.Signal, Bool, Bool, Bool)] = [
            // signal, recording, switching, closes
            (.interruptionBegan, true, false, true),
            (.mediaServicesReset, true, false, true),
            (.recorderStopped, true, false, true),
            (.interruptionEnded, true, false, false), // already closed at .began; a new take needs the listener
            (.interruptionBegan, false, false, false), // nothing recording
            (.recorderStopped, false, false, false),
            (.interruptionBegan, true, true, false), // Stop, Discard or a start already has the recorder
            (.recorderStopped, true, true, false)
        ]
        for (signal, recording, switching, closes) in table {
            XCTAssertEqual(
                WatchRecordingCut.closesTake(signal, isRecording: recording, isSwitching: switching), closes,
                "\(signal) recording=\(recording) switching=\(switching)"
            )
        }
    }

    // MARK: The notification's tap

    func testTheTapRecordsAgainOnlySoonAfterTheCut() {
        XCTAssertTrue(WatchRecordingCut.resumes(cutAt: now, tappedAt: now))
        XCTAssertTrue(WatchRecordingCut.resumes(cutAt: now, tappedAt: now.addingTimeInterval(WatchRecordingCut.resumeWithin)))
        XCTAssertFalse(WatchRecordingCut.resumes(cutAt: now, tappedAt: now.addingTimeInterval(WatchRecordingCut.resumeWithin + 1)))
        XCTAssertFalse(WatchRecordingCut.resumes(cutAt: now, tappedAt: now.addingTimeInterval(-5)), "a clock that went back")
    }

    func testTheTargetGoesThroughTheNotificationAndBack() {
        for target in [WatchRecordingTarget.episode, .session] {
            XCTAssertEqual(WatchRecordingCut.target(userInfoValue: WatchRecordingCut.userInfoValue(target)), target)
        }
        XCTAssertNil(WatchRecordingCut.target(userInfoValue: nil))
        XCTAssertNil(WatchRecordingCut.target(userInfoValue: "Episode"))
        XCTAssertNil(WatchRecordingCut.target(userInfoValue: 1))
    }

    func testTheWordsFitTheReservedLines() {
        // Under Record two footnote lines are kept (#6478); about 24 characters a line on the smallest Watch.
        XCTAssertLessThanOrEqual(WatchRecordingCut.note.count, 56)
        XCTAssertFalse(WatchRecordingCut.note.contains("Recording"), "the screen must stop saying Recording after a cut")
    }

    // MARK: A recording the app was ended in the middle of

    private func orphan(_ id: String, duration: TimeInterval) -> WatchRecordingFolder.Orphan {
        WatchRecordingFolder.Orphan(
            url: URL(fileURLWithPath: "/tmp/\(id).\(WatchRecordingFolder.recordingExtension)"), createdAt: now,
            duration: duration, sha256: "sha-\(id)"
        )
    }

    func testOnlyAnOrphanThatPlaysIsSent() {
        var ledger = WatchMarginLedger()
        let added = WatchRecordingFolder.adopt(
            [orphan("plays", duration: 4.2), orphan("no-index", duration: 0), orphan("nan", duration: .nan)], into: &ledger, now: now
        )
        XCTAssertEqual(added, ["plays", "no-index", "nan"], "every take is kept: none is deleted")
        XCTAssertEqual(ledger.due(now: now, inFlight: []), ["plays"], "a take that won't play is never sent on its own")
        for id in ["no-index", "nan"] {
            XCTAssertEqual(ledger.held(id)?.status, .rejected(reason: WatchRecordingCut.unplayableReason), id)
            XCTAssertEqual(ledger.headline(id, now: now)?.words, "Not filed", id)
            XCTAssertEqual(ledger.display(id, now: now), .couldNotFile(WatchRecordingCut.unplayableReason), id)
        }
    }

    func testRetrySendsAnUnplayableTakeAndDeleteLetsItGo() {
        var ledger = WatchMarginLedger()
        WatchRecordingFolder.adopt([orphan("a", duration: 0), orphan("b", duration: 0)], into: &ledger, now: now)
        ledger.retry("a")
        XCTAssertEqual(ledger.due(now: now, inFlight: []), ["a"])
        XCTAssertEqual(ledger.delete("b"), "b.\(WatchRecordingFolder.recordingExtension)")
        XCTAssertNil(ledger.held("b"))
    }

    func testHoldingAnUnplayableTakeNeverChangesAMarginAlreadyHeld() {
        var ledger = WatchMarginLedger()
        let transfer = WatchMarginTransfer(id: "a", wallStart: now, durationMs: 3_000, sha256: "sha-a")
        ledger.record(transfer, fileName: "a.m4a", now: now)
        ledger.holdUnplayable(transfer, fileName: "a.m4a", reason: WatchRecordingCut.unplayableReason, now: now)
        XCTAssertEqual(ledger.held("a")?.status, .saved)
    }

    // MARK: The Watch app runs this

    private func watchSource(_ name: String) throws -> String {
        let root = try TestInputs.directory(.appWatchApp).standardizedFileURL
        let source = try String(contentsOf: root.appending(path: name), encoding: .utf8)
        return source.split(separator: "\n").map { $0.split(separator: "//", maxSplits: 1, omittingEmptySubsequences: false).first ?? "" }
            .joined(separator: "\n")
    }

    func testTheWatchAppListensForCutsAndKeepsTheTake() throws {
        let recorder = try watchSource("Sources/WatchMarginRecorder.swift")
        XCTAssertTrue(recorder.contains("AVAudioSession.interruptionNotification"), "the recorder must hear a call or Siri")
        XCTAssertTrue(recorder.contains("AVAudioSession.mediaServicesWereResetNotification"))
        XCTAssertTrue(recorder.contains("WatchRecordingCut.closesTake("), "the recorder must decide with the tested rule")
        XCTAssertTrue(recorder.contains("heard(.recorderStopped)"), "the level poll must catch a recorder stopped some other way")
        XCTAssertTrue(recorder.contains("stop(cutShort: true)"), "a cut must close and file the take through Stop's path")
        let app = try watchSource("Sources/SpokenMarginsWatchApp.swift")
        XCTAssertTrue(app.contains("WatchCutShortNotice.install()"), "the notification's tap needs its delegate at launch")
    }

    func testTheWatchAppKeepsRecordingWithTheWristDown() throws {
        let plist = try watchSource("Info.plist")
        guard let keyRange = plist.range(of: "<key>UIBackgroundModes</key>") else {
            return XCTFail("the Watch app declares no background mode, so a Margin stops when the wrist goes down")
        }
        let after = plist[keyRange.upperBound...]
        let array = after[..<(after.range(of: "</array>")?.upperBound ?? after.endIndex)]
        XCTAssertTrue(array.contains("<string>audio</string>"))
    }
}
