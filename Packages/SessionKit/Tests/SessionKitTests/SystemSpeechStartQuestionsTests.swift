import Foundation
import XCTest
@testable import SessionKit
@testable import SessionKitAudio
#if canImport(AVFoundation)
import AVFoundation

/// #5741: asking a speech synthesizer whether it is speaking waits on the speech service, and one press of Play asked
/// several times on the main thread. These count the questions, and check that the answers are as they were.
final class SystemSpeechStartQuestionsTests: XCTestCase {
    private var questions = 0
    private var engineSaysSpeaking = false
    private var queued: [(synthesizer: AVSpeechSynthesizer, utterance: AVSpeechUtterance)] = []

    private func makeClient() throws -> SystemSpeechPlaybackClient {
        let client = SystemSpeechPlaybackClient(voiceIdentifier: nil, speechRate: AVSpeechUtteranceDefaultSpeechRate)
        client.speakNarration = { [unowned self] in queued.append(($0, $1)) }
        client.readIsSpeaking = { [unowned self] _ in
            questions += 1
            return engineSaysSpeaking
        }
        _ = try client.prepareSpeechText("One short passage to read aloud.")
        return client
    }

    func testAStartAsksTheSynthesizerNothing() throws {
        let client = try makeClient()
        XCTAssertEqual(client.diagnosticIntent, "stopped")
        try client.setMixesWithOtherAudio(false)
        try client.setPlaybackVolume(0.5)
        try client.play(targetId: "a")
        XCTAssertEqual(client.diagnosticIntent, "playing")
        XCTAssertEqual(queued.count, 1)

        try client.pause()
        XCTAssertEqual(client.diagnosticIntent, "paused")
        try client.play(targetId: "a")
        XCTAssertEqual(client.diagnosticIntent, "playing")
        XCTAssertEqual(queued.count, 2)
        XCTAssertEqual(questions, 0)
    }

    /// Once every queued passage is done, only the synthesizer knows if it is still speaking, so it is still asked.
    func testAnEmptyQueueStillAsksASynthesizerThatHasSpoken() throws {
        let client = try makeClient()
        try client.play(targetId: "a")
        let entry = try XCTUnwrap(queued.last)
        client.speechSynthesizer(entry.synthesizer, didStart: entry.utterance)
        client.speechSynthesizer(entry.synthesizer, didFinish: entry.utterance)

        engineSaysSpeaking = true
        XCTAssertEqual(client.diagnosticIntent, "playing")
        engineSaysSpeaking = false
        XCTAssertEqual(client.diagnosticIntent, "stopped")
        XCTAssertEqual(questions, 2)
    }

    @MainActor
    func testStoppingPreviewsDoesNothingUntilOneHasBeenSpoken() {
        var said = 0, silenced = 0
        let voice = SpeechPreviewVoice(say: { _, _ in said += 1 }, silence: { _ in silenced += 1 })
        voice.stop()
        XCTAssertEqual(silenced, 0, "no preview, nothing to stop")
        voice.speak(AVSpeechUtterance(string: "A preview."))
        voice.stop()
        voice.stop()
        XCTAssertEqual(said, 1)
        XCTAssertEqual(silenced, 1, "the preview is stopped, once")
    }
}
#endif
