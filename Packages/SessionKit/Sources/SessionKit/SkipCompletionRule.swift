import Foundation

/// #5835: whether skipping to the next queued item counts the one left behind as finished. "Only near the end"
/// (owner, 2026-12-05); anywhere earlier the item keeps its place and stays unfinished.
///
/// Near the end is the last tenth of the item or its last three minutes, whichever is longer, and never more than its
/// last quarter, so a short item isn't finished by a skip just after it starts. The quarter is where the playback
/// screen starts offering Mark complete (`PlaybackCompletionOffer.fallbackFraction`).
public enum SkipCompletionRule {
    public static let tailFraction = 0.1
    public static let tailSeconds = 180.0
    public static let largestTailFraction = 1 - PlaybackCompletionOffer.fallbackFraction

    public static func isNearEnd(remainingSeconds: Double, totalSeconds: Double) -> Bool {
        guard totalSeconds > 0, remainingSeconds >= 0 else { return false }
        let tail = min(max(totalSeconds * tailFraction, tailSeconds), totalSeconds * largestTailFraction)
        return remainingSeconds <= tail
    }

    /// A podcast or other audio, by its own length. False while the place or the length is unknown.
    public static func isNearEnd(mediaTimeMs: Int?, durationMs: Int?) -> Bool {
        guard let mediaTimeMs, let durationMs, mediaTimeMs >= 0 else { return false }
        return isNearEnd(remainingSeconds: Double(max(0, durationMs - mediaTimeMs)) / 1_000,
                         totalSeconds: Double(durationMs) / 1_000)
    }

    /// Text read aloud, by the estimated listening time at the listener's speed. False while the place is unknown.
    public static func isNearEnd(textOffset: Int?, textLength: Int, playbackSpeed: Double) -> Bool {
        guard let textOffset, textOffset >= 0,
              let estimate = ListeningTimeEstimator.estimate(
                totalCharacters: textLength, charactersHeard: textOffset, playbackSpeed: playbackSpeed)
        else { return false }
        return isNearEnd(remainingSeconds: estimate.remainingSeconds, totalSeconds: estimate.totalSeconds)
    }
}
