import AVFoundation
import SessionKit
import SessionKitAudio
import XCTest

/// #3365: the iPhone's voice, rendered by the shipped `WrittenMarginReader` into a real file, opened by a real
/// `AVAudioPlayer`, leveled the way a recording is, and played for a couple of seconds. On a runtime whose speech
/// service doesn't answer it skips, as the other system-voice tests do (#768). What it sounds like is the owner's phone.
final class WrittenMarginReadingRuntimeTests: XCTestCase {
    @MainActor
    func testARenderedReadingOpensLevelsAndPlays() async throws {
        executionTimeAllowance = 180 // the first write in a fresh simulator can take minutes (#1230)
        try await SystemVoiceRuntime.requireAnsweringVoice()
        let directory = FileManager.default.temporaryDirectory.appending(path: "written-margin-runtime-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reader = WrittenMarginReader(directory: directory)
        let reading = WrittenMarginReading(intro: WrittenMarginReading.intro(senderName: "Cole"), text: "Lovely harbour. Hear the gulls near the end.")

        let file = try await reader.rendered(reading)
        XCTAssertTrue(reader.isReady(reading))
        XCTAssertEqual(file.deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [file.lastPathComponent], "only the finished file is kept")

        let player = try AVAudioPlayer(contentsOf: file)
        XCTAssertGreaterThan(player.duration, 1, "a sentence is more than a second of speech")

        // #5907: the cache's answer says why a reading was not leveled. Thrown away, a red run said only "nil", twice in
        // one process on main-t3 at 183dd48, and passed in the class alone, so nobody could tell a silent render (the voice
        // wrote a file of the right length with no speech in it, which a listener would hear as nothing) from a leveler
        // fault. The rendered file's own loudness goes in the message, so the next red run names which it was.
        let cache = LeveledMarginCache(directory: directory.appending(path: "leveled", directoryHint: .isDirectory))
        let outcome = await cache.level(file)
        guard case .leveled(let leveled) = outcome else {
            return XCTFail("the reading levels like a recording, but the cache answered \(outcome.diagnosticValue); the rendered reading measured \(Self.loudness(of: file))")
        }
        XCTAssertEqual(cache.readyCopy(for: file), leveled, "the leveled copy is the one the next play finds")
        let leveledPlayer = try AVAudioPlayer(contentsOf: leveled)
        XCTAssertGreaterThan(leveledPlayer.duration, 1)

        // Wait for the player to reach a second, not a fixed two seconds then a look (#5907: a loaded runner read 0.0 after
        // the sleep twice, then passed on retry). The 10 s ceiling is only a guard; a player that never advances still fails.
        XCTAssertTrue(leveledPlayer.play())
        try await pollUntil(timeout: .seconds(10)) { leveledPlayer.currentTime > 1 }
        XCTAssertGreaterThan(leveledPlayer.currentTime, 1, "the reading advanced while it played")
        leveledPlayer.stop()
    }

    /// #5923: the file `rendered` hands over is finished: its CAF `data` chunk names its real size. The client closed its
    /// writer only when TextToSpeech let go of the write callback, so a reading could be moved, hashed, leveled and played
    /// while its header still said "size unknown" (-1). A probe on branch-t3 (dda4ebd) saw every reading's bytes change in
    /// the two seconds after it was handed over, same size and frames, so the leveled copy was filed under a hash the
    /// finished file no longer had, and under load the leveler read an unfinished file and gave up. Checked on the header,
    /// not by waiting: the header says whether the writer has finished.
    func testARenderedReadingIsAFinishedFileWhenHandedOver() async throws {
        executionTimeAllowance = 180
        try await SystemVoiceRuntime.requireAnsweringVoice()
        let directory = FileManager.default.temporaryDirectory.appending(path: "written-margin-finished-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reader = WrittenMarginReader(directory: directory)
        for index in 0..<3 {
            let reading = WrittenMarginReading(intro: WrittenMarginReading.intro(senderName: "Cole"), text: "Lovely harbour number \(index). Hear the gulls near the end.")
            let file = try await reader.rendered(reading)
            let bytes = try Data(contentsOf: file)
            let data = try XCTUnwrap(Self.cafDataChunk(in: bytes), "reading \(index) is a CAF file with a data chunk")
            XCTAssertNotEqual(data.declaredSize, -1, "reading \(index) was handed over before its writer finished (data size still unknown)")
            XCTAssertGreaterThan(data.declaredSize, 4, "reading \(index)'s data chunk holds audio, not only its edit count")
            XCTAssertLessThanOrEqual(data.declaredSize, Int64(bytes.count - data.bodyOffset), "reading \(index)'s data chunk fits in the file")
        }
    }

    /// The `data` chunk of a CAF file: the size its header declares and where its body starts. CAF is big-endian: an 8-byte
    /// file header, then chunks of a 4-byte type, an 8-byte size and the body.
    private static func cafDataChunk(in bytes: Data) -> (declaredSize: Int64, bodyOffset: Int)? {
        let raw = [UInt8](bytes)
        guard raw.count >= 8, String(decoding: raw[0..<4], as: UTF8.self) == "caff" else { return nil }
        var offset = 8
        while offset + 12 <= raw.count {
            let type = String(decoding: raw[offset..<offset + 4], as: UTF8.self)
            let size = raw[offset + 4..<offset + 12].reduce(Int64(0)) { ($0 << 8) | Int64($1) }
            let body = offset + 12
            if type == "data" { return (size, body) }
            guard size >= 0, size <= Int64(raw.count - body) else { return nil }
            offset = body + Int(size)
        }
        return nil
    }

    /// The rendered file's integrated loudness and peak, for a failure message: "silent" when nothing passes the -70 LUFS gate.
    private static func loudness(of file: URL) -> String {
        guard let measured = try? MarginLoudnessLeveler.measure(fileAt: file) else { return "unreadable" }
        let integrated = measured.integratedLUFS.map { String(format: "%.1f LUFS", $0) } ?? "silent (below -70 LUFS)"
        return "\(integrated), peak \(String(format: "%.1f", measured.truePeakDBTP)) dBTP"
    }

    /// #3391: an on-device voice that can't render (removed, hot, out of time) must leave a real iPhone-voice reading the
    /// player opens, never silence. A real render, so it needs the speech service.
    func testAnOnDeviceVoiceThatCannotRenderFallsBackToARealIPhoneReading() async throws {
        executionTimeAllowance = 180
        try await SystemVoiceRuntime.requireAnsweringVoice()
        struct VoiceGone: Error {}
        let directory = FileManager.default.temporaryDirectory.appending(path: "written-margin-ondevice-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let reader = WrittenMarginReader(directory: directory)
        let voice = WrittenMarginOnDeviceStage(key: "test-voice") { _, _, _ in throw VoiceGone() }
        let reading = WrittenMarginReading(intro: WrittenMarginReading.intro(senderName: "Cole"), text: "Lovely harbour. Hear the gulls near the end.")

        let file = try await reader.rendered(reading, onDevice: voice)
        XCTAssertTrue(reader.isReady(reading))
        XCTAssertEqual(file, reader.fileURL(for: reading), "the iPhone voice's reading is at the iPhone voice's path, not the on-device one's")
        let player = try AVAudioPlayer(contentsOf: file)
        XCTAssertGreaterThan(player.duration, 1, "the iPhone voice read the whole Margin after the on-device voice failed")
    }

    /// The default English voice silently skips Japanese and Hindi, which left only "Cole wrote:" that was then marked heard.
    /// The render must use the note's own voice, so its file is longer than the intro's alone.
    func testANoteInAnotherScriptIsReadWholeNotJustTheIntro() async throws {
        executionTimeAllowance = 180
        try await SystemVoiceRuntime.requireAnsweringVoice()
        let notes = [
            ("ja-JP", "これは素晴らしい港です。最後にカモメの声が聞こえます。", 2.0),
            ("hi-IN", "यह एक बहुत सुंदर बंदरगाह है और मुझे यह पसंद है।", 2.0),
            ("zh-CN", "Great point. 你好世界。Listen again.", 1.5), // a mixed note: the one voice says the English too
            ("ja-JP", "ok はい", 0.3),
        ]
        var checked = 0
        var skipped: [String] = []
        for (language, words, margin) in notes {
            guard AVSpeechSynthesisVoice(language: language) != nil else { skipped.append("no \(language) voice installed"); continue }
            let directory = FileManager.default.temporaryDirectory.appending(path: "written-margin-script-\(UUID().uuidString)", directoryHint: .isDirectory)
            defer { try? FileManager.default.removeItem(at: directory) }
            let reader = WrittenMarginReader(directory: directory)
            let intro = WrittenMarginReading.intro(senderName: "Cole")
            let introOnly = try AVAudioPlayer(contentsOf: try await reader.rendered(WrittenMarginReading(intro: intro, text: "ok", itemId: "intro")))
            let whole = try AVAudioPlayer(contentsOf: try await reader.rendered(WrittenMarginReading(intro: intro, text: words, itemId: "note")))
            XCTAssertGreaterThan(whole.duration, introOnly.duration + margin, "\(language): the note itself was spoken, not only \"\(intro)\"")
            checked += 1
        }
        if checked == 0 { throw XCTSkip("this Mac has no Japanese or Hindi voice installed: \(skipped.joined(separator: "; "))") }
    }
}
