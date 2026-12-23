import Foundation

/// Which Margin a save hands to transcription. The save names the Margin it stored (`SessionEngine.lastStoredMargin`),
/// and the Margin is read again from its own session. The app used to guess it as "the newest pending Margin with audio
/// in the playing item's session", which misses a Margin filed under another item: a thought spoken while the weekly
/// Listen Back plays is stored on its source's session (#5630), so it never got its words, and a phrase-ended one kept
/// "stop margin". The guess could also pick an older pending Margin of the playing session and cut the phrase from it.
public enum SavedMarginTranscription {
    /// The stored Margin as it reads now, when it still waits for its words; nil when nothing was stored, the Margin is
    /// gone, or it needs no transcription (written, or already transcribed). When its session can't be read, the stored
    /// value itself is judged, so a failed read never drops a Margin the save just stored.
    public static func margin(saved: Interjection?, loadSession: (String) throws -> [Interjection]) -> Interjection? {
        guard let saved else { return nil }
        let current: Interjection
        if let margins = try? loadSession(saved.sessionId) {
            guard let found = margins.first(where: { $0.id == saved.id }) else { return nil }
            current = found
        } else {
            current = saved
        }
        return needsWords(current) ? current : nil
    }

    /// The stored Margin as it reads now from its own session, whatever its transcription state; nil when nothing was
    /// stored or it is gone. For the steps after a save that are about the Margin, not its words (the listening signal).
    public static func stored(_ saved: Interjection?, loadSession: (String) throws -> [Interjection]) -> Interjection? {
        guard let saved else { return nil }
        guard let margins = try? loadSession(saved.sessionId) else { return saved }
        return margins.first { $0.id == saved.id }
    }

    /// A spoken Margin whose words have not been asked for yet.
    public static func needsWords(_ margin: Interjection) -> Bool {
        margin.transcriptionStatus == "pending" && margin.audioPath != nil
    }
}
