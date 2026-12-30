import Foundation

/// What the top banner knows about the screen around it (#6208). Cole, 2026-12-12: banners were "not possible to dismiss,
/// and redundant", stayed "even when they're covering something like the paste option", and should be "more aware of
/// their surroundings so they don't cover up critical UI or stay present when they are no longer needed".
///
/// The rules live here so the host can test them: when a banner's one button is already done, where it goes when a control
/// that must stay reachable (a Paste) is on screen, when a swipe closes it, and how many lines it shows.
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
        case .getTheRest: return false // the opening's own page offers it, and that is covered above (#7148)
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

    /// Where a banner goes. An error always takes its own space at the top and pushes the screen down (#310, #1149). Any
    /// other banner floats over the top of the screen, except while a control marked keep-clear (a Paste) is on screen:
    /// then it is drawn right above that control, inside the same screen, so the Paste moves down below it (#6208).
    ///
    /// Two earlier tries failed on the Test Desk, with the banner still on the Library's copied-link card: moving the
    /// floating banner below the Paste by measuring frames (3feb639), and putting it in the root's top inset (0428472),
    /// which the Library, inside the tab view, did not move for. Drawing it beside the Paste depends on neither.
    /// The cost: the Paste moves down while the banner shows (#1149's worry for rows); the banner is short, has a ×, and
    /// leaves when its button is done.
    public enum Placement: Equatable, Sendable {
        case floatsOverContent
        case aboveKeepClearControl
        case pushesContentDown
    }

    public static func placement(kind: FeedbackBannerPolicy.Kind, keepClearOnScreen: Bool) -> Placement {
        if kind == .error { return .pushesContentDown }
        return keepClearOnScreen ? .aboveKeepClearControl : .floatsOverContent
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
