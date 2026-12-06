#if os(macOS) && canImport(AVFoundation)
import AVFoundation
import Foundation
import SessionKit
import SessionKitPersistence
import XCTest
@testable import SessionKitAudio

/// #5593: Remove and Undo on "Missed tries to end the Margin?", on a real generated m4a, real AVFoundation and a real
/// SQLite store. The words are fixtures; the recording, the store and the files are real.
final class MarginEndTailRemovalTests: XCTestCase {
    private var directory: URL!
    private var store: SQLiteSessionStore!
    private var engine: SessionEngine!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "end-tail-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory.appending(path: "interjections"), withIntermediateDirectories: true)
        store = try SQLiteSessionStore(path: directory.appending(path: "store.sqlite").path)
        let item = Item(id: "item-text", title: "Text", mediaType: "text", text: "Source.", externalReference: nil, status: "ready")
        try store.saveItem(item)
        try store.saveSession(Session(
            id: "session-A", itemId: item.id, status: "in_progress", phase: .itemPlayback, currentTargetType: .itemTextTTS,
            currentTargetId: item.id, position: Position(), completionPercent: 0, playbackRate: 1
        ))
        engine = SessionEngine(
            profile: RuntimeCapabilityProfile(id: "phone-tablet-online", displayName: "Phone / Tablet Online", capabilities: [
                "sync": ["canonical_persistence"], "playback": ["realtime_tts"], "interjection": ["record_audio", "capture_text_anchor"],
            ]),
            repository: store,
            now: { Date(timeIntervalSince1970: 1_700_000_500) }
        )
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var audioURL: URL { directory.appending(path: "interjections/m1.m4a") }

    private func tone(seconds: Double) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let file = try AVAudioFile(forWriting: audioURL, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
        ])
        let frames = AVAudioFrameCount(44_100 * seconds)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for frame in 0..<Int(frames) { samples[frame] = Float(0.3 * sin(2 * .pi * 440 * Double(frame) / 44_100)) }
        try file.write(from: buffer)
    }

    /// The owner's Margin: "We kept going." then "And margin?" twice and a clipped "And", 0.7 s apart. "going." ends at
    /// 1,100 ms; the first "And" starts at 1,800.
    private func margin(tidy: String? = nil) -> Interjection {
        let spoken: [(String, Int)] = [("We", 100), ("kept", 500), ("going.", 800), ("And", 1_800), ("margin?", 2_200),
                                       ("And", 3_200), ("margin?", 3_600), ("And", 4_600)]
        let text = spoken.map(\.0).joined(separator: " ")
        var margin = Interjection(
            id: "m1", itemId: "item-text", sessionId: "session-A", targetType: .item, targetId: "item-text",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000), roughPercent: 40,
            anchor: Anchor(anchorType: .text, startChar: 0, endChar: 7, anchorBefore: "Source.", anchorAfter: ""),
            audioPath: "interjections/m1.m4a", audioStatus: "saved", transcriptionStatus: "transcribed",
            transcript: text, cleanedTranscript: tidy, displayText: tidy ?? text, status: "active"
        )
        margin.alignedTranscript = AlignedInterjectionTranscript(text: text, localeIdentifier: "en_US", segments: spoken.enumerated().map {
            AlignedTranscriptSegment(id: "s\($0.offset)", text: $0.element.0, startMs: $0.element.1, endMs: $0.element.1 + 300)
        })
        if tidy != nil {
            margin.tidyDecision = MarginTidyDecision(choice: .usedTidy, source: .fillers, decidedAt: Date(timeIntervalSince1970: 1))
        }
        return margin
    }

    private func loaded() throws -> Interjection {
        try XCTUnwrap(try store.loadInterjections(sessionId: "session-A").first { $0.id == "m1" })
    }

    private func write(_ before: MarginEndAttemptTail.Words, _ after: MarginEndAttemptTail.Words) -> Bool {
        (try? engine.putBackEndTail(interjectionId: "m1", sessionId: "session-A", before: after, after: before)) ?? false
    }

    private func putBack(_ before: MarginEndAttemptTail.Words, _ after: MarginEndAttemptTail.Words) -> Bool {
        (try? engine.putBackEndTail(interjectionId: "m1", sessionId: "session-A", before: before, after: after)) ?? false
    }

    private func remove(_ margin: Interjection) async throws -> MarginEndTailRemoval.Removal {
        let tail = try XCTUnwrap(MarginEndAttemptTail.find(interjection: margin, audioFileExists: true))
        let prepared = await MarginEndTailRemoval.prepare(tail: tail, before: .init(margin), audioURL: audioURL)
        return try XCTUnwrap(MarginEndTailRemoval.commit(try XCTUnwrap(prepared), writeWords: write, putBackWords: putBack))
    }

    func testRemoveCutsTheRecordingAndTheWordsAtOnePointAndUndoPutsEveryByteBack() async throws {
        try tone(seconds: 6)
        let original = margin()
        try store.saveInterjection(original)
        let bytes = try Data(contentsOf: audioURL)

        let removal = try await remove(original)
        let removed = try loaded()
        XCTAssertEqual(removed.transcript, "We kept going.")
        XCTAssertEqual(removed.displayText, "We kept going.")
        XCTAssertEqual(removed.alignedTranscript?.segments.map(\.text), ["We", "kept", "going."])
        guard case .milliseconds(let trimmedMs) = RecordedFileDuration.measure(audioURL) else { return XCTFail("unreadable") }
        XCTAssertEqual(Double(trimmedMs), 1_650, accuracy: 150, "cut 150 ms before the first try, after the last kept word")
        XCTAssertTrue(FileManager.default.fileExists(atPath: removal.backupURL.path))

        XCTAssertTrue(removal.undo(putBackWords: putBack, writeWords: write))
        XCTAssertEqual(try loaded(), original, "every field comes back")
        XCTAssertEqual(try Data(contentsOf: audioURL), bytes, "the recording's bytes come back")
        XCTAssertFalse(FileManager.default.fileExists(atPath: removal.backupURL.path))
        XCTAssertFalse(removal.undo(putBackWords: putBack, writeWords: write), "a second Undo does nothing")
    }

    func testFinishKeepsTheRemovalAndDeletesTheBackup() async throws {
        try tone(seconds: 6)
        try store.saveInterjection(margin())
        let removal = try await remove(margin())
        removal.finish()
        XCTAssertFalse(FileManager.default.fileExists(atPath: removal.backupURL.path))
        XCTAssertEqual(try loaded().transcript, "We kept going.")
        XCTAssertFalse(removal.undo(putBackWords: putBack, writeWords: write), "no Undo after the sheet closed")
    }

    func testATidyTextInUseIsTrimmedWithTheWords() async throws {
        try tone(seconds: 6)
        let original = margin(tidy: "We kept going. And margin? And margin?")
        try store.saveInterjection(original)
        _ = try await remove(original)
        let removed = try loaded()
        XCTAssertEqual(removed.cleanedTranscript, "We kept going.")
        XCTAssertEqual(removed.displayText, "We kept going.")
        XCTAssertEqual(removed.tidyDecision, original.tidyDecision, "the tidy answer is not touched")
    }

    func testAFailedTrimChangesNothing() async throws {
        // A file shorter than the cut point fails the length check: nothing is written.
        try tone(seconds: 0.5)
        let original = margin()
        try store.saveInterjection(original)
        let bytes = try Data(contentsOf: audioURL)
        let tail = try XCTUnwrap(MarginEndAttemptTail.find(interjection: original, audioFileExists: true))
        let prepared = await MarginEndTailRemoval.prepare(tail: tail, before: .init(original), audioURL: audioURL)
        XCTAssertNil(prepared)
        XCTAssertEqual(try loaded(), original)
        XCTAssertEqual(try Data(contentsOf: audioURL), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: audioURL.deletingLastPathComponent().path), ["m1.m4a"])
    }

    func testWordsThatChangedMeanwhileKeepTheRecordingWhole() async throws {
        try tone(seconds: 6)
        let original = margin()
        try store.saveInterjection(original)
        let bytes = try Data(contentsOf: audioURL)
        let tail = try XCTUnwrap(MarginEndAttemptTail.find(interjection: original, audioFileExists: true))
        let made = await MarginEndTailRemoval.prepare(tail: tail, before: .init(original), audioURL: audioURL)
        let prepared = try XCTUnwrap(made)
        _ = try store.updateInterjection(id: "m1", sessionId: "session-A") { $0.transcript = "Heard again" }
        XCTAssertNil(MarginEndTailRemoval.commit(prepared, writeWords: write, putBackWords: putBack))
        XCTAssertEqual(try Data(contentsOf: audioURL), bytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: audioURL.deletingLastPathComponent().path), ["m1.m4a"])
    }

    func testABackupLeftByAKilledAppIsSweptAtLaunchAndNothingElse() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "end-tail-\(UUID().uuidString)"))
        MarginEndTailRemoval.PendingBackups.defaults = defaults
        defer { MarginEndTailRemoval.PendingBackups.defaults = .standard }
        try tone(seconds: 6)
        try store.saveInterjection(margin())
        let removal = try await remove(margin()) // the app is killed here: no finish, no Undo
        let unrelated = directory.appending(path: "interjections/other.m4a.before-trim")
        try Data("x".utf8).write(to: unrelated)
        MarginEndTailRemoval.resetSweepForTesting()
        XCTAssertEqual(MarginEndTailRemoval.sweepLeftoverBackups(), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: removal.backupURL.path))
        XCTAssertEqual(try loaded().transcript, "We kept going.", "the removal stands")
        XCTAssertTrue(FileManager.default.fileExists(atPath: unrelated.path), "only a held backup goes")
        XCTAssertEqual(MarginEndTailRemoval.sweepLeftoverBackups(), 0, "once per launch")
        XCTAssertEqual(MarginEndTailRemoval.PendingBackups.all, [])
    }
}
#endif
