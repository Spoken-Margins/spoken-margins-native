import Foundation
import SessionKit

/// Sending replies back to the friend who shared (#3221). What the offer holds and how the friend is named is
/// decided in SessionKit (`ReplyBackOffer`); this file reads what the Margins screen already holds and opens the
/// share sheet on it.
extension Gate1AppModel {
    /// The "Share replies with <friend>" offer for an item, or nil when the listener has made no Margin on it since
    /// they imported a friend's packet. Read from the rows the Margins screen already published, so it adds no
    /// store read to the screen.
    func replyBackOffer(itemID: String) -> ReplyBackOffer? {
        var layers: [String: ImportedCommentaryLayer] = [:]
        for row in sharedMarginRows where row.layer.itemId == itemID { layers[row.layer.id] = row.layer }
        guard !layers.isEmpty else { return nil }
        return ReplyBackOffer.make(
            localMargins: marginRows.filter { $0.interjection.itemId == itemID }.map(\.interjection),
            layers: Array(layers.values),
            introLinkIDs: ShareLinkIntroMarks().all()
        )
    }

    /// Opens the Share sheet as "Share replies with <friend>", on its review step: the replies are included (with no
    /// linked reply, the Margins the ordinary Share would pick), the listener's other new Margins are listed and left
    /// out, and nothing the friend sent is in it.
    func openReplyBackExport(itemID: String) {
        guard !rejectNavigationOrSessionMutationWhileRecording("open_reply_back") else { return }
        guard let offer = replyBackOffer(itemID: itemID) else {
            return reportFailure("You haven't made a Margin here since you opened your friend's.")
        }
        do {
            selectedItem = try loadItemDetail(id: itemID, store: requireStore())
            presentReplyBackShare(offer)
        } catch { reportFailure(error, context: "Open reply export failed") }
    }

    /// Prepares the sheet for the offer and opens it. Like every Share from the player (#1507), the reply sheet starts on
    /// its review: with the answers picked the listener meets a receipt and the way to send; with nothing picked `begin`
    /// still starts on the choice (#3792). "Back to selection" is one tap away.
    func presentReplyBackShare(_ offer: ReplyBackOffer) {
        prepareShareInterjections(candidates: offer.candidates, replyBack: offer)
        if isSharingInterjectionsPresented {
            sharingState.draftsPreparedForExport = true
            sharingState.entry = .reviewDefaults
        }
    }
}
