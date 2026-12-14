import Foundation

/// Whether a transcription failed because the recording holds no words (#6155 audit): the speech client throws rather
/// than return blank text on silence (`SystemSpeechTranscriptionClient`: `empty_transcript(…)` from the chunked
/// recognizer, `long_form_speech_transcript_empty` from the iOS 26 path, `interjection_audio_chunk_empty(…)` when a
/// chunk came back blank, and Apple's own "No speech detected", kAFAssistantErrorDomain 1110). A friend's silent voice
/// Margin is stored with blank words on this answer, so it is tried once, not after every launch. Any other failure (no
/// recogniser, the file gone, the hold) is not this.
public enum TranscriptionHeardNothing {
    private static let markers = [
        "empty_transcript(",
        "long_form_speech_transcript_empty",
        "interjection_audio_chunk_empty(",
        "kAFAssistantErrorDomain Code=1110",
        "No speech detected",
    ]

    public static func matches(_ error: Error) -> Bool {
        matches(description: String(describing: error))
    }

    public static func matches(description: String) -> Bool {
        markers.contains { description.contains($0) }
    }
}
