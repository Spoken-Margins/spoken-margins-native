import SessionKit

/// The arrival preview's one decision (#3216, #5704), for the item page's Play and for ▶ on a row. The page asked it in
/// the view, so a row's ▶, which starts without opening the item, never reached the preview.
extension Gate1AppModel {
    /// Whether Play on the open item shows the arrival preview first: a friend's unheard Margins, no place to carry on
    /// from, no finished listen, and no catch-up (a reply to the listener's own Margin is a conversation, not a first
    /// meeting, #4785). False for any item but the open one: its rows, sessions and Margins are the open item's.
    func arrivalPreviewDue(itemId: String) -> Bool {
        guard itemId == selectedItem.id, selectedItemCatchUp == nil else { return false }
        return MarginsArrivalPreview.shows(
            MarginsTabSource(model: self).countedRows,
            resumePlace: selectedItemPreferredContinuationSession?.position,
            hasFinishedSession: selectedItemHasFinishedSession)
    }

    /// The open item's saved listen is finished, so Play begins a new one ("Replay").
    var selectedItemHasFinishedSession: Bool {
        guard let session = selectedItemPreferredContinuationSession else { return false }
        return !SessionContinuation.continueResumes(session)
    }

    /// Catch-up (#4785) on the open item: it is finished (the Library row's `isCompleted`, which is
    /// `ItemFinishedRule.isFinished`) and a new Margin answers one of the listener's own. Built from the Margins that
    /// play, as the page's intro counts them; replies that can't play aren't caught up on (#5400).
    var selectedItemCatchUp: ConversationCatchUp? {
        let finished = libraryItems.first(where: { $0.id == selectedItem.id })?.isCompleted ?? false
        return ConversationCatchUp.make(isFinished: finished, waiting: newSharedMargins(itemId: selectedItem.id).map(\.waitingMargin))
    }

    /// ▶ on a row (#5704). A friend's item the row shows no place on is opened first, as a tap on the row opens it, and
    /// asked the page's own condition: when the preview is due the page shows and presses Play, which brings up the
    /// preview; otherwise `otherwise`, the row's own action, runs as it always did and the page never shows. Every
    /// other row runs `otherwise` at once.
    func startFromRow(itemId: String, otherwise: @escaping () -> Void) {
        guard let row = libraryItems.first(where: { $0.id == itemId }), FriendArrivalRowStart.mightArrive(row: row) else {
            return otherwise()
        }
        openItemFromTap(id: itemId, rowStart: otherwise)
    }

    /// The page's side of `startFromRow`: whether the page now showing `itemId` presses Play once. One-shot.
    func takeRowStartPlay(itemId: String) -> Bool {
        itemPlayIntent.take(itemId: itemId) { backgroundRefresh.isCurrentOpen($0) }
    }
}
