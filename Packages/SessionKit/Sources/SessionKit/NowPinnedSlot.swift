import Foundation

/// #4715: who may use the Now pane's one pinned slot. A friend's Margin card and a footnote card each keep it first, and
/// while a recording holds navigation nothing else is drawn there. The Speech Recognition card waits on this one rule, so
/// the view and its test read the same inputs.
///
/// #5966: the guided start's "Guided start done" line has the screen to itself for its two seconds; the card comes up
/// once it has gone, so the two are never on screen together (the order #5036's Design gives: done line, then the ask).
public struct NowPinnedSlot: Equatable, Sendable {
    public var friendsMarginCardShowing: Bool
    public var footnoteCardShowing: Bool
    public var recordingIsLocked: Bool
    public var guideDoneLineShowing: Bool

    public init(friendsMarginCardShowing: Bool, footnoteCardShowing: Bool, recordingIsLocked: Bool,
                guideDoneLineShowing: Bool = false) {
        self.friendsMarginCardShowing = friendsMarginCardShowing
        self.footnoteCardShowing = footnoteCardShowing
        self.recordingIsLocked = recordingIsLocked
        self.guideDoneLineShowing = guideDoneLineShowing
    }

    /// True when the Speech Recognition card may take the slot.
    public var isFreeForSpeechAsk: Bool {
        !friendsMarginCardShowing && !footnoteCardShowing && !recordingIsLocked && !guideDoneLineShowing
    }
}
