#if canImport(AVFoundation)
import AVFoundation

/// The system voice that reads a Settings preview aloud.
///
/// Every playback start stops a preview that may still be sounding. Asking a synthesizer whether it is speaking waits on
/// the speech service, 41 to 51 ms of the main thread on each press of Play, preview or not (#5741). This makes no
/// synthesizer until a preview is spoken, and a stop with no preview to stop does nothing.
@MainActor
public final class SpeechPreviewVoice {
    private let say: (AVSpeechSynthesizer, AVSpeechUtterance) -> Void
    private let silence: (AVSpeechSynthesizer) -> Void
    private var synthesizer: AVSpeechSynthesizer?
    /// A preview was handed over and nothing has stopped it since. It may have ended by itself.
    private var mayBeSpeaking = false

    public convenience init() {
        self.init(say: { $0.speak($1) }, silence: { $0.stopSpeaking(at: .immediate) })
    }

    init(
        say: @escaping (AVSpeechSynthesizer, AVSpeechUtterance) -> Void,
        silence: @escaping (AVSpeechSynthesizer) -> Void
    ) {
        self.say = say
        self.silence = silence
    }

    public func speak(_ utterance: AVSpeechUtterance) {
        let synthesizer = self.synthesizer ?? AVSpeechSynthesizer()
        self.synthesizer = synthesizer
        mayBeSpeaking = true
        say(synthesizer, utterance)
    }

    /// Stops a preview that is still sounding.
    public func stop() {
        guard mayBeSpeaking, let synthesizer else { return }
        mayBeSpeaking = false
        silence(synthesizer)
    }
}
#endif
