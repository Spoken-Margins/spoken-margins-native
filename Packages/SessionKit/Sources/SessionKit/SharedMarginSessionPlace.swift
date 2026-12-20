import Foundation

/// The clock a session counts positions on, for placing a friend's Margin in it (#6459).
///
/// - `media`: a recording with its own times (a podcast episode, a meeting): positions are milliseconds and a friend's
///   Margin sits at its time in the listener's copy, else the sender's time (`SharedMarginPlaybackPosition`).
/// - `text`: text read with the phone's voice, or an article that is not playing: positions are characters.
/// - `narration`: an article's prepared narration or its publisher's recording: positions are milliseconds on that
///   recording, and a Margin matched in the listener's text is found on it the way `SessionEngine.seekText` finds a
///   passage.
public enum SharedMarginClock: Sendable {
    case media
    case text
    case narration(SharedMarginNarrationMap)

    /// Milliseconds or characters.
    public var countsMilliseconds: Bool {
        switch self {
        case .media, .narration: return true
        case .text: return false
        }
    }

    /// The clock for an item no session is playing: a podcast or other recording counts time; an article, PDF or book
    /// counts characters. Text order is narration order, so an article's Margins sort the same either way.
    public static func resting(itemType: SharedItemType) -> SharedMarginClock {
        switch itemType {
        case .text, .pdf, .epub: return .text
        case .podcast, .other: return .media
        }
    }
}

/// Where a place in an article's text is heard on the recording now playing it: its prepared narration's segments, or
/// the publisher's map (`PublisherAudioPlayback.mediaTimeMs(textOffset:)`), the same maps `SessionEngine.seekText` uses.
public struct SharedMarginNarrationMap: Sendable {
    private let lookup: @Sendable (Int) -> Int?
    /// Whether `seekText` still gets to a passage this map doesn't reach. Only a publisher's recording does: there the
    /// article reads on from the passage with on-device speech (#547). A prepared narration has no such fallback, so
    /// `seekText` refuses a place past its render (`PreparedNarrationTextSeekTests`) and a tap must not be sent there
    /// (audit on 476eeb7, finding 1).
    public let readsOnPastItsEnd: Bool

    /// Prepared narration: `PreparedNarrationFallback.mediaTimeMs(textOffset:timeline:)`.
    public init(timeline: TranscriptTimeline) {
        lookup = { PreparedNarrationFallback.mediaTimeMs(textOffset: $0, timeline: timeline) }
        readsOnPastItsEnd = false
    }

    /// A publisher's recording, through its text map, then its timeline's segments where the map has no answer, the
    /// order `seekText` asks them in (audit on 476eeb7, finding 2).
    public init(publisher: PublisherAudioPlayback) {
        lookup = {
            publisher.mediaTimeMs(textOffset: $0)
                ?? PreparedNarrationFallback.mediaTimeMs(textOffset: $0, timeline: publisher.timeline)
        }
        readsOnPastItsEnd = true
    }

    /// A map from a lookup, for tests and for callers that already hold one.
    public init(readsOnPastItsEnd: Bool = false, _ lookup: @escaping @Sendable (Int) -> Int?) {
        self.lookup = lookup
        self.readsOnPastItsEnd = readsOnPastItsEnd
    }

    /// The time the recording reaches `textOffset`, or nil where it doesn't (a partly rendered article).
    public func mediaTimeMs(textOffset: Int) -> Int? {
        guard textOffset >= 0, let ms = lookup(textOffset), ms >= 0 else { return nil }
        return ms
    }
}

/// A friend's Margin's one position in the session the listener is in (#6459): what Skim stops, Now's nearby Margins,
/// the Margins lists and review order all ask, so none of them has to know which kind of place the Margin got.
///
/// - On `media`: its time in the listener's copy, else the sender's time, marked approximate (as
///   `SharedMarginPlaybackPosition`).
/// - On `text`: the passage matched in the listener's text (approximate unless the match is verified), as before. A time
///   from another voice's clock is never a place here.
/// - On `narration`: the matched passage, found on the narration's clock. Only when the listener's text has no match does
///   the sender's offset stand in, found on the same clock, and only when the Margin carries no offset at all does the
///   sender's time stand in; both approximate. A verified passage the recording doesn't reach yet has no place: the
///   sender's time would put it at another passage.
///
/// A Margin the placement pass found twice (ambiguous) or reported missing from the listener's edition never takes the
/// sender's offset, which would name a passage the match ruled out.
public struct SharedMarginSessionPlace: Sendable, Equatable {
    /// Milliseconds on a `media` or `narration` clock, characters on a `text` clock.
    public let position: Int
    public let isApproximate: Bool

    public init(position: Int, isApproximate: Bool) {
        self.position = position
        self.isApproximate = isApproximate
    }

    public init?(_ margin: ImportedCommentaryInterjection, clock: SharedMarginClock) {
        switch clock {
        case .media:
            guard let playback = SharedMarginPlaybackPosition(margin) else { return nil }
            self.init(position: playback.mediaTimeMs, isApproximate: playback.isApproximate)
        case .text:
            // Offsets as before #6459: only a match in the listener's own text. A Skim stop at the sender's offset would be one
            // no tap can start (a text Margin plays only from a match, `SharedMarginReplyPlace`).
            guard let local = Self.localText(margin) else { return nil }
            self.init(position: local.offset, isApproximate: !local.verified)
        case .narration(let map):
            if let local = Self.localText(margin) {
                guard let ms = map.mediaTimeMs(textOffset: local.offset) else { return nil }
                self.init(position: ms, isApproximate: !local.verified)
            } else if let sender = Self.senderText(margin) {
                guard let ms = map.mediaTimeMs(textOffset: sender) else { return nil }
                self.init(position: ms, isApproximate: true)
            } else if let ms = margin.anchorEvidence.mediaTimeMs, ms >= 0, Self.senderPlaceAllowed(margin) {
                self.init(position: ms, isApproximate: true)
            } else {
                return nil
            }
        }
    }

    /// The evidence classes that place a text Margin for sure, as `SharedMarginPlacementStatus.isPlaced` has it.
    static let verifiedTextClasses: Set<AnchorResolutionEvidenceClass> = [.articleTextVerified, .exactEdition, .recipientConfirmed]

    static func localText(_ margin: ImportedCommentaryInterjection) -> (offset: Int, verified: Bool)? {
        let resolution = margin.resolution
        guard !resolution.isAmbiguous, let start = resolution.localStartChar, start >= 0 else { return nil }
        return (start, verifiedTextClasses.contains(resolution.evidenceClass))
    }

    private static func senderText(_ margin: ImportedCommentaryInterjection) -> Int? {
        guard senderPlaceAllowed(margin), let start = margin.anchorEvidence.startChar, start >= 0 else { return nil }
        return start
    }

    private static func senderPlaceAllowed(_ margin: ImportedCommentaryInterjection) -> Bool {
        let resolution = margin.resolution
        return !resolution.isAmbiguous && resolution.evidenceClass != .absentFromRecipientEdition
    }
}

/// Where a friend's Margin's moment (lead-in, voice, then the source) plays (#6459). On an article's narration it is the
/// Margin's place there (`SharedMarginSessionPlace`), the one its Skim stop and its Margins row show; anywhere else the
/// moment keeps `SharedMarginPlaybackPosition`, a podcast's time or the sender's.
///
/// On a partly rendered narration a Margin matched past the render has no place on the narration's clock. Its Play button
/// is still offered (`SharedMarginListPlay.canPlay` knows no clock), so the tap must not fail there (audit on 0253d69,
/// finding 1): on a publisher's recording, a Margin the passage route can find (`goesToPassage`) goes to its passage, where
/// `seekText` reads on with on-device speech; any other, and every one on a prepared narration (whose `seekText` refuses a
/// place past the render, audit on 476eeb7), keeps the moment at `SharedMarginPlaybackPosition`, as before #6459.
public enum SharedMarginMomentPlace {
    public static func position(
        _ margin: ImportedCommentaryInterjection, sessionClock: SharedMarginClock?
    ) -> SharedMarginPlaybackPosition? {
        if let sessionClock, case .narration = sessionClock,
           let place = SharedMarginSessionPlace(margin, clock: sessionClock) {
            return SharedMarginPlaybackPosition(mediaTimeMs: place.position, isApproximate: place.isApproximate)
        }
        return SharedMarginPlaybackPosition(margin)
    }

    /// Whether a tap that would play this Margin's moment goes to its passage instead: the session is on a recording whose
    /// `seekText` reads on past its map (`readsOnPastItsEnd`: a publisher's, never a prepared narration), the recording
    /// doesn't reach the Margin's place yet, and the Margin is matched at one passage of the
    /// listener's text in a way the passage route finds (a text placement the prompts offer, `SharedMarginPrompts.plan`,
    /// on a layer they include, `isLayerPlaybackEligible`). A match the prompts don't offer would only fail there.
    public static func goesToPassage(
        _ margin: ImportedCommentaryInterjection, in layer: ImportedCommentaryLayer, sessionClock: SharedMarginClock?
    ) -> Bool {
        guard let sessionClock, case .narration(let map) = sessionClock, map.readsOnPastItsEnd,
              SharedMarginSessionPlace(margin, clock: sessionClock) == nil,
              SharedMarginSessionPlace.localText(margin) != nil,
              margin.resolution.localMediaTimeMs == nil,
              SharedMarginPlacementStatus.isPlaced(margin.resolution) else { return false }
        return SharedMarginPrompts.isLayerPlaybackEligible(layer, records: [margin])
    }
}
