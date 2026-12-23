import Foundation

/// Where the source moves to before a reply to a shared Margin is recorded or written (#473), so the reply is
/// anchored to the moment it answers. A podcast Margin has a time; an article or PDF Margin that the app matched
/// in the listener's text has a character offset. Anything else has no place to send the listener to, so there is
/// no Reply to offer: a reply recorded wherever the source happens to be would be anchored to the wrong passage.
public enum SharedMarginReplyPlace: Equatable, Sendable {
    case media(timeMs: Int)
    case text(charOffset: Int)

    public init?(_ interjection: ImportedCommentaryInterjection) {
        // A match in the listener's own text comes first. An article the sender heard as prepared narration also sends
        // that narration's time (`SessionEngine.buildAnchor`), which `SharedMarginPlaybackPosition` falls back to, but it
        // is another voice's clock: Reply sought it, which a text session refuses, or landed on the wrong passage of the
        // listener's own narration (#6425). The passage is found on narration too (`SessionEngine.seekText`).
        if let start = Self.verifiedTextStart(interjection.resolution) {
            self = .text(charOffset: start)
            return
        }
        if let position = SharedMarginPlaybackPosition(interjection) {
            self = .media(timeMs: position.mediaTimeMs)
            return
        }
        return nil
    }

    /// Where the listener's copy matched the Margin's words, when it matched them at one place.
    static func verifiedTextStart(_ resolution: ImportedAnchorResolution) -> Int? {
        guard resolution.evidenceClass == .articleTextVerified, !resolution.isAmbiguous,
              let start = resolution.localStartChar, start >= 0 else { return nil }
        return start
    }
}
