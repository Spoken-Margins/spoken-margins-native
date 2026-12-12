import Foundation

/// What the top banner knows about the screen around it (#6208). Cole, 2026-12-12: banners were "not possible to dismiss,
/// and redundant", stayed "even when they're covering something like the paste option", and should be "more aware of
/// their surroundings so they don't cover up critical UI or stay present when they are no longer needed".
///
/// Three rules live here so the host can test them: when a banner's one button is already done, how far a banner moves
/// down to keep clear of a control that must stay reachable (a Paste), and when a swipe closes it.
public enum FeedbackBannerSurroundings {
    /// What the listener has in front of them, for a banner's done test.
    public struct Context: Equatable, Sendable {
        /// Nothing is playing, paused or recording (`AddedToLibraryConfirmation.nowPlayingIsEmpty`).
        public var nowPlayingIsEmpty: Bool
        /// The item in Now Playing, if any.
        public var playingItemId: String?
        /// The item whose own screen (the item page or its playback screen) is in front, if any.
        public var openItemId: String?

        public init(nowPlayingIsEmpty: Bool, playingItemId: String? = nil, openItemId: String? = nil) {
            self.nowPlayingIsEmpty = nowPlayingIsEmpty
            self.playingItemId = playingItemId
            self.openItemId = openItemId
        }
    }

    /// Whether an "Added …" banner's next step is already done or offered on screen, so the banner should leave.
    ///
    /// - Play now: once anything is in Now Playing its tap does nothing (`playNowAfterAdding`), and once the listener has
    ///   opened the item, its own screen has Play.
    /// - Play next: once the item itself is playing, or its own screen (which has Play Next in its menu) is open.
    /// - Follow: once the show is followed, or the item's screen (which carries Follow) is open.
    public static func isDone(
        _ step: AddedToLibraryConfirmation.NextStep, itemId: String, showIsFollowed: Bool, context: Context
    ) -> Bool {
        if context.openItemId == itemId { return true }
        switch step {
        case .playNow: return !context.nowPlayingIsEmpty
        case .playNext: return context.playingItemId == itemId
        case .follow: return showIsFollowed
        }
    }

    /// Whether an import outcome's Open (or Keep separate) banner is done: the listener is on that item or playing it.
    public static func isDone(_ action: AddedToLibraryConfirmation.OutcomeAction, itemId: String, context: Context) -> Bool {
        switch action {
        case .open: return context.openItemId == itemId || context.playingItemId == itemId
        // Keep separate is offered only here: its item's screen has "Make it a draft of…" but not Keep separate.
        case .keepSeparate: return false
        }
    }

    /// A vertical stretch of the screen, in points from the top.
    public struct Band: Equatable, Sendable {
        public var top: Double
        public var bottom: Double

        public init(top: Double, bottom: Double) {
            self.top = top
            self.bottom = bottom
        }

        func overlaps(_ other: Band) -> Bool { top < other.bottom && other.top < bottom }
    }

    /// How far down the banner moves so it covers no keep-clear band (a Paste control), with `gap` points between. Bands it
    /// doesn't touch are left alone. When moving below them would push it past `limit` (the bottom of the space it may
    /// use), it stays where it is and returns 0: covering is then unavoidable, and a band that low is rarely under it.
    public static func downwardShift(banner: Band, keepClear: [Band], gap: Double = 8, limit: Double = .infinity) -> Double {
        let height = banner.bottom - banner.top
        var top = banner.top
        // Bands sorted from the top: each one the moved banner still touches pushes it below that band.
        for band in keepClear.filter({ $0.bottom > $0.top }).sorted(by: { $0.top < $1.top }) {
            if Band(top: top, bottom: top + height).overlaps(band) { top = band.bottom + gap }
        }
        guard top + height <= limit else { return 0 }
        return top - banner.top
    }

    /// Whether a drag on the banner closes it: an upward swipe of at least 24 pt, or a flick whose predicted end is
    /// 60 pt up. A downward drag never closes it.
    public static func swipeCloses(translation: Double, predictedEnd: Double) -> Bool {
        translation <= -24 || predictedEnd <= -60
    }

    /// The message's line limit: nil (the whole text) at accessibility sizes; at ordinary sizes an error keeps six lines and
    /// anything else two, with the title cut in the middle, so an "Added …" banner can't grow to three lines (#6208).
    public static func messageLineLimit(kind: FeedbackBannerPolicy.Kind, accessibilitySize: Bool) -> Int? {
        if accessibilitySize { return nil }
        return kind == .error ? 6 : 2
    }

    /// A banner that takes taps (an error, one with a button, or one VoiceOver holds) always shows its × and closes on a
    /// swipe up. One that takes no taps lets every touch through to the screen and leaves on its timer.
    public static func takesTaps(kind: FeedbackBannerPolicy.Kind, offersAction: Bool, staysUntilDismissed: Bool) -> Bool {
        kind == .error || offersAction || staysUntilDismissed
    }
}
