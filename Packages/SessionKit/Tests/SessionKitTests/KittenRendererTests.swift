import AVFoundation
import Foundation
import XCTest
import SessionKitTestInputs
@testable import SessionKit
@testable import SessionKitSupertonic

/// Tests of the bundled fallback voice (#849) with the real model, text front end and ONNX runtime, on the Mac.
/// The model is in the repository (Git LFS), so these skip only when it hasn't been pulled, and not even then
/// where `CI` or `SM_REQUIRE_MODELS` is set (#1893): a runner without LFS must not report green.
final class KittenRendererTests: XCTestCase {
    private var assets: KittenAssetLocation!
    private var outputDirectory: URL!

    override func setUpWithError() throws {
        // The voice files live in the app; a package checked out alone skips these tests, naming `voiceAssets`.
        assets = KittenAssetLocation(rootURL: try TestInputs.directory(.voiceAssets))
        // A Git LFS pointer is a few hundred bytes; the real model is about 57 MB.
        try TestInputs.requireModel(at: assets.modelURL)
        outputDirectory = FileManager.default.temporaryDirectory.appending(path: "kitten-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        if let outputDirectory { try? FileManager.default.removeItem(at: outputDirectory) }
    }

    private static let prose = [
        "The committee met on Tuesday to discuss the proposal, which had been circulating among members for several weeks and had attracted a surprising amount of criticism from both sides.",
        "Most of the objections concerned cost. A smaller group worried that the timeline was unrealistic, given how many agencies would have to coordinate their efforts across three separate fiscal years.",
        "In the end, the chair suggested a compromise that nobody liked but everyone could tolerate; the vote passed narrowly, seven to six, after nearly four hours of debate.",
        "Supporters point to a 2019 pilot in which 91.4% of participants reported shorter waits, while opponents argue that the pilot's sites were not typical.",
        "Neither side expects a quick resolution, and both say they are preparing for a long autumn of hearings, amendments and, quite possibly, a court challenge.",
    ]

    /// About `minutes` of prose: paragraphs of the sample sentences, numbered so no two repeat exactly.
    private func article(minutes: Int) -> String {
        let paragraphs = (0..<(minutes * 5)).map { index in
            "Section \(index + 1). " + (0..<4).map { Self.prose[(index + $0) % Self.prose.count] }.joined(separator: " ")
        }
        return paragraphs.joined(separator: "\n\n")
    }

    private func residentMegabytes() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return status == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }

    /// The speed bar for the soak, in seconds of audio per second of compute (#3534). 4x is the C2 M2 bar and holds on
    /// the owner's Macs and the lane's build Mac. GitHub's hosted Macs are a mixed pool. Of the 13 SOAK lines in the
    /// logs kept from hosted Mac runs that failed (7-day retention, read 2026-11-08), 5 ran at 4.9x to 5.8x and 7 at
    /// 3.5x to 4.0x, with compute time equal to clock time, so the difference is the machine and not load; the 13th ran
    /// at 2.2x and also broke the 1 s pause bar. The 7 failed on the 4x bar alone, with nothing wrong in the renderer.
    /// On a hosted runner (GitHub sets RUNNER_ENVIRONMENT to `github-hosted` there and `self-hosted` on the lane Mac)
    /// the bar is 3x: it still fails a renderer that has lost about 15 to 25% of its speed on the slower hosted
    /// class (3x against 3.5x to 4.0x), and the 1 s pause and memory bars stay as they are.
    static func soakSpeedBar(environment: [String: String]) -> Double {
        environment["RUNNER_ENVIRONMENT"] == "github-hosted" ? 3 : 4
    }

    /// The machine's CPU name, for the SOAK line, so a speed that misses its bar says which hardware it ran on.
    private func cpuBrand() -> String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return "unknown CPU" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else { return "unknown CPU" }
        return String(cString: buffer)
    }

    func testTheSoakSpeedBarIsFourOffHostedRunnersAndThreeOnThem() {
        XCTAssertEqual(Self.soakSpeedBar(environment: [:]), 4, "the owner's Mac")
        XCTAssertEqual(Self.soakSpeedBar(environment: ["RUNNER_ENVIRONMENT": "self-hosted"]), 4, "the lane's build Mac")
        XCTAssertEqual(Self.soakSpeedBar(environment: ["RUNNER_ENVIRONMENT": "github-hosted"]), 3)
        XCTAssertEqual(Self.soakSpeedBar(environment: ["GITHUB_ACTIONS": "true"]), 4, "GITHUB_ACTIONS is set on the lane Mac too")
    }

    func testRendersASentenceAsAReadableWavWithTheKittenEngineTag() async throws {
        let renderer = try KittenNarrationRenderer(assets: assets, outputDirectory: outputDirectory, governor: OnDeviceVoiceGovernor())
        let result = try await renderer.render(text: Self.prose[0])
        XCTAssertEqual(result.engine, "kitten")
        XCTAssertEqual(result.sampleRate, 24_000)
        XCTAssertGreaterThan(result.duration, 5)
        XCTAssertLessThan(result.duration, 20)
        let file = try AVAudioFile(forReading: result.audioURL)
        XCTAssertEqual(Double(file.length) / file.processingFormat.sampleRate, result.duration, accuracy: 0.05)
        var diagnostics = await renderer.diagnostics()
        XCTAssertEqual(diagnostics.sessionLoadCount, 1)
        XCTAssertEqual(diagnostics.generatedFileCount, 1)
        await renderer.discardGeneratedAudio(at: URL(fileURLWithPath: "/tmp/not-mine.wav"))
        await renderer.discardGeneratedAudio(at: result.audioURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.audioURL.path))
        diagnostics = await renderer.diagnostics()
        XCTAssertEqual(diagnostics.generatedFileCount, 0)
        await renderer.unload()
        _ = try await renderer.render(text: "Loads again after an unload.")
        diagnostics = await renderer.diagnostics()
        XCTAssertEqual(diagnostics.sessionLoadCount, 2)
    }

    /// Each odd input has the outcome the real model gives it (measured with the bundled model): text with nothing
    /// to say yields too little audio to keep (`emptyAudio`), and anything pronounceable renders. A change that
    /// makes everything throw, or everything render, fails here.
    func testOddInputsHaveTheirOwnOutcome() async throws {
        let renderer = try KittenNarrationRenderer(assets: assets, outputDirectory: outputDirectory, governor: OnDeviceVoiceGovernor())
        do { _ = try await renderer.render(text: "  \n "); XCTFail("empty text must throw") } catch { XCTAssertEqual(error as? KittenNarrationError, .emptyText) }

        // No sound to make: punctuation, a dash and an emoji come back as too short to keep. (A lone letter was here
        // too, but only because the tail cut took its sound: a chunk ending on a bare word is closed with a comma now,
        // #5538, and what the model makes of a lone "A" is no outcome worth pinning.)
        for text in ["...", "—", "🎧"] {
            do {
                let result = try await renderer.render(text: text)
                XCTFail("\(text) should have no audio, got \(result.duration) s")
            } catch {
                XCTAssertEqual(error as? KittenNarrationError, .emptyAudio, text)
            }
        }
        // Spoken: digits become words, and abbreviations are expanded.
        let digits = try await renderer.render(text: "42")
        XCTAssertGreaterThan(digits.duration, 0.15, "forty-two")
        let abbreviations = try await renderer.render(text: "Mr. Dr. St. etc.")
        XCTAssertGreaterThan(abbreviations.duration, 1.0, "mister doctor saint et cetera")
    }

    /// A chunk the chunker cut at a comma or a space ends on a bare word. Kitten then spoke into the 0.21 s tail the
    /// renderer cuts, so the file ended in the middle of the last syllable: "asked them," "rely on AI," and "mostly
    /// technological" were heard clipped on the owner's phone (#5538). Measured with this model on the host, such a
    /// file ended at -19 to -49 dBFS before the fix and ends at -56 to -77 dBFS after it, so the bar is -52 dBFS
    /// (RMS 0.0025) over the file's last 20 ms. A sentence with its full stop is checked alongside.
    func testAChunkEndingOnABareWordIsRenderedToItsEnd() async throws {
        let renderer = try KittenNarrationRenderer(assets: assets, outputDirectory: outputDirectory, governor: OnDeviceVoiceGovernor())
        let chunks = [
            "The researchers handed the results back to the committee and asked them,",
            "Most of the new tools on the market now rely on AI,",
            "After years of careful study, the panel concluded that the problem was technological",
            "The cat sat on the mat",
            "She opened the window and listened.",
        ]
        for text in chunks {
            let result = try await renderer.render(text: text)
            let file = try AVAudioFile(forReading: result.audioURL)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let samples = try XCTUnwrap(buffer.floatChannelData?[0])
            let count = Int(buffer.frameLength)
            let window = Int(file.processingFormat.sampleRate * 0.020)
            XCTAssertGreaterThan(count, window, text)
            var energy = 0.0
            for index in (count - window)..<count { energy += Double(samples[index]) * Double(samples[index]) }
            let rms = (energy / Double(window)).squareRoot()
            XCTAssertLessThan(rms, 0.0025, "the file ends inside a word: \(text)")
        }
    }

    func testMissingAssetsAreNamed() throws {
        let empty = KittenAssetLocation(rootURL: outputDirectory)
        XCTAssertThrowsError(try KittenNarrationRenderer(assets: empty, outputDirectory: outputDirectory, governor: OnDeviceVoiceGovernor())) {
            XCTAssertEqual($0 as? KittenNarrationError, .missingAsset("kitten_tts_nano_v0_8.onnx"))
        }
    }

    // #1679: heat hands narration to Kitten, and Kitten used to render flat out in the background, so iOS stopped the
    // app for its CPU use about a minute after the phone was locked. A backgrounded Kitten render now waits out the
    // rest its last inference earned, by the shared governor's rule, before the next inference; with the app in front
    // nothing waits.
    func testABackgroundedRenderWaitsBeforeTheNextInferenceAndAForegroundOneDoesNot() async throws {
        final class Slept: @unchecked Sendable {
            private let lock = NSLock()
            private var total: TimeInterval = 0
            var seconds: TimeInterval { lock.withLock { total } }
            func add(_ seconds: TimeInterval) { lock.withLock { total += seconds } }
        }
        // Real time for the inference; a rest moves the clock on without sleeping.
        let slept = Slept()
        let governor = OnDeviceVoiceGovernor(now: { ProcessInfo.processInfo.systemUptime + slept.seconds }, sleep: { slept.add($0) })
        let renderer = try KittenNarrationRenderer(assets: assets, outputDirectory: outputDirectory, governor: governor)

        _ = try await renderer.render(text: Self.prose[0])
        _ = try await renderer.render(text: Self.prose[1])
        XCTAssertEqual(slept.seconds, 0, "with the app in front a render is not slowed down")

        governor.setAppBackgrounded(true)
        let background = try await renderer.render(text: Self.prose[2])
        let paced = try XCTUnwrap(governor.debugPacingRecords.last)
        XCTAssertGreaterThan(paced.delay, 0, "\(governor.debugPacingRecords)")
        XCTAssertGreaterThanOrEqual(paced.delay, paced.inference * (1 / OnDeviceInferencePacingPolicy.backgroundWorkDutyCycle - 1) - 0.000_1,
                                    "at least the wall-time rest Supertonic gets")
        XCTAssertEqual(slept.seconds, 0, "the chunk itself is handed back at once")
        _ = try await renderer.render(text: Self.prose[3])
        XCTAssertGreaterThan(slept.seconds, paced.delay * 0.8, "the next inference waited out the rest")
        XCTAssertLessThanOrEqual(slept.seconds, paced.delay + 0.000_1)
        XCTAssertLessThan(paced.inference + paced.delay, background.duration,
                          "paced, Kitten still renders faster than the chunk plays (#1673)")
    }

    /// A long article through the fallback voice, read as the player plans it (a short first chunk, then the
    /// article's own chunks), with each next chunk starting the moment the one before it ends or, when it
    /// isn't ready, when it is. No pause between chunks may pass 1 s. `SPEECH_SOAK_MINUTES` sets the length
    /// (30 for the full soak; 6 by default so the fast loop stays short). This is the renderer on the Mac: the
    /// phone's speed is the owner's Low Power Mode check, and the in-app wiring is `SupertonicSpeechTests`.
    ///
    /// Compute time, not wall time (#1648): a render's cost is the CPU time the process spent on it, which a busy Mac
    /// can't stretch the way it stretches the clock (the wall-clock version failed at load averages of 60 and up with
    /// the same code). The model runs on one thread here, so CPU time is what the render would take alone on a core;
    /// the app's two threads measured faster than one (C2 M2), so passing the bars on one is the stricter check.
    /// The wall-clock time is printed for the log and is not asserted. The speed bar is `soakSpeedBar` (#3534).
    func testALongArticleThroughTheFallbackVoiceNeverPausesOverOneSecond() async throws {
        let minutes = Int(ProcessInfo.processInfo.environment["SPEECH_SOAK_MINUTES"] ?? "") ?? 6
        let text = article(minutes: minutes)
        let spoken = NarrationChunkPlanner.spokenPlan(spokenText: SpeechTextNormalizer.normalize(text), articleText: text, articleSpokenStart: 0)
        let chunks = NarrationChunkPlanner.splittingFirstChunk(
            of: spoken.chunks, spokenText: SpeechTextNormalizer.normalize(text), playheadOffset: 0)
        let renderer = try KittenNarrationRenderer(assets: assets, outputDirectory: outputDirectory, threads: 1, governor: OnDeviceVoiceGovernor())
        let speedBar = Self.soakSpeedBar(environment: ProcessInfo.processInfo.environment)

        var renderedChunks = 0, rendered = 0.0, wall = 0.0, audio = 0.0, ends = 0.0, longestPause = 0.0, firstReady = 0.0, memoryAfterFirst = 0.0, peak = 0.0
        for (index, chunk) in chunks.enumerated() {
            let started = Date(), cpuStarted = OnDeviceVoiceGovernor.processCPUTime()
            let result = try await renderer.render(text: chunk.text)
            wall += Date().timeIntervalSince(started)
            rendered += OnDeviceVoiceGovernor.processCPUTime() - cpuStarted
            audio += result.duration
            renderedChunks += 1
            // The player starts this chunk when the previous one ends, or when this one is ready.
            let begins = max(rendered, ends)
            if index == 0 { firstReady = rendered; memoryAfterFirst = residentMegabytes() } else { longestPause = max(longestPause, begins - ends) }
            ends = begins + result.duration
            peak = max(peak, residentMegabytes())
            await renderer.discardGeneratedAudio(at: result.audioURL)
            if audio >= Double(minutes) * 60 { break }
        }
        print(String(format: "SOAK %d min article: %.0f s of audio from %d chunks in %.0f s of compute (%.1fx; %.0f s on the clock, %.1fx), first audio after %.2f s, longest pause %.2f s, memory %.0f MB after the first chunk, peak %.0f MB; %@, %d cores, bar %.0fx",
                     minutes, audio, renderedChunks, rendered, audio / rendered, wall, audio / wall, firstReady, longestPause, memoryAfterFirst, peak,
                     cpuBrand(), ProcessInfo.processInfo.activeProcessorCount, speedBar))
        // Each assertion carries the numbers that decide it, because CI shows a red step as `Failed: <test>` plus the
        // first assertion messages, and the SOAK line above stays in a log that expires (#3534). The speed bar is 4x
        // (C2 M2) and 3x on a hosted runner. Kept short: a failure message is cut at 240 characters.
        let context = String(format: "SOAK %.1fx/%.0fx bar, pause %.2f s, mem +%.0f MB, %@, %d cores",
                             audio / rendered, speedBar, longestPause, peak - memoryAfterFirst,
                             cpuBrand(), ProcessInfo.processInfo.activeProcessorCount)
        XCTAssertGreaterThan(rendered, 0, "CPU clock unreadable; \(context)")
        XCTAssertGreaterThanOrEqual(audio, Double(minutes) * 60 * 0.95, "audio short; \(context)")
        XCTAssertLessThanOrEqual(longestPause, 1.0, "pause bar 1 s; \(context)")
        XCTAssertGreaterThan(audio / rendered, speedBar, "speed bar; \(context)")
        XCTAssertLessThan(peak - memoryAfterFirst, 500, "memory climb; \(context)")
    }
}
