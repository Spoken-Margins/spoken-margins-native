import Foundation

/// #4715: who may use the Now pane's one pinned slot. A friend's Margin card and a footnote card each keep it first, and
/// while a recording holds navigation nothing else is drawn there. The Speech Recognition card waits on this one rule, so
/// the view and its test read the same inputs.
///
/// #5966: the guided start's "Guided start done" line has the screen to itself for its two seconds; the card comes up
/// once it has gone, so the two are never on screen together (the order #5036's Design gives: done line, then the ask).
/// `guidedStartEnding` covers the whole end: from the first Margin's save while the guide still runs (hear it land's end
/// lets the card out a store read before the guide hears of it, which would flash the card) through the done line.
public struct NowPinnedSlot: Equatable, Sendable {
    public var friendsMarginCardShowing: Bool
    public var footnoteCardShowing: Bool
    public var recordingIsLocked: Bool
    public var guidedStartEnding: Bool
    /// #6006: a "Hear what changed" run's card holds the slot while its run lasts.
    public var draftChangesCardShowing: Bool

    public init(friendsMarginCardShowing: Bool, footnoteCardShowing: Bool, recordingIsLocked: Bool,
                guidedStartEnding: Bool = false, draftChangesCardShowing: Bool = false) {
        self.friendsMarginCardShowing = friendsMarginCardShowing
        self.footnoteCardShowing = footnoteCardShowing
        self.recordingIsLocked = recordingIsLocked
        self.guidedStartEnding = guidedStartEnding
        self.draftChangesCardShowing = draftChangesCardShowing
    }

    /// True when the Speech Recognition card may take the slot.
    public var isFreeForSpeechAsk: Bool {
        !friendsMarginCardShowing && !footnoteCardShowing && !recordingIsLocked && !guidedStartEnding && !draftChangesCardShowing
    }

    /// #6006: the "Hear what changed" card shows only while a friend's Margin card and a footnote card leave the slot free.
    public var isFreeForDraftChanges: Bool {
        !friendsMarginCardShowing && !footnoteCardShowing
    }
}
