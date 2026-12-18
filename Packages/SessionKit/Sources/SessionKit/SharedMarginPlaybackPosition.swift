import Foundation

/// Where to play a shared podcast Margin when the listener taps it (#158).
///
/// Uses the best position the recipient has: a match in their own copy, else the sender's time. Anything short
/// of a verified match is marked approximate, so the app never presents a guess as a placement. A Margin matched in
/// the listener's text has no time here, even when the sender sent one: its place is the passage.
public struct SharedMarginPlaybackPosition: Sendable, Equatable {
    public let mediaTimeMs: Int
    public let isApproximate: Bool

    public init?(_ interjection: ImportedCommentaryInterjection) {
        let resolution = interjection.resolution
        if !resolution.isAmbiguous, let local = resolution.localMediaTimeMs, local >= 0 {
            switch resolution.evidenceClass {
            case .exactEdition, .transcriptVerified, .acousticVerified, .fused, .recipientConfirmed:
                self.init(mediaTimeMs: local, isApproximate: false)
                return
            case .mapInterpolated, .timestampFallback:
                self.init(mediaTimeMs: local, isApproximate: true)
                return
            case .articleTextVerified, .ambiguous, .absentFromRecipientEdition, .unresolved:
                break
            }
        }
        // A Margin matched in the listener's own text is at that passage, not at a time. An article the sender heard as
        // prepared narration sends that narration's time too (`SessionEngine.buildAnchor`), but it is another voice's
        // clock: falling back to it sent Reply, Play and go-to to a seek a text session refuses, or to the wrong passage
        // of the listener's own narration (#6425). `SharedMarginReplyPlace` then takes the passage.
        if Self.hasVerifiedTextPlace(resolution) { return nil }
        guard let sender = interjection.anchorEvidence.mediaTimeMs, sender >= 0 else { return nil }
        self.init(mediaTimeMs: sender, isApproximate: true)
    }

    /// The listener's copy matched the Margin's words at one place: the same test `SharedMarginReplyPlace` uses for `.text`.
    static func hasVerifiedTextPlace(_ resolution: ImportedAnchorResolution) -> Bool {
        guard resolution.evidenceClass == .articleTextVerified, !resolution.isAmbiguous,
              let start = resolution.localStartChar else { return false }
        return start >= 0
    }

    public init(mediaTimeMs: Int, isApproximate: Bool) {
        self.mediaTimeMs = mediaTimeMs
        self.isApproximate = isApproximate
    }
}
