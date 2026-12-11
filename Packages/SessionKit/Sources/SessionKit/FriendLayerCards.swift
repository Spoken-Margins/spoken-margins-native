import Foundation

/// Which of an item's imported layers get a friend's card on the item screen and the Timeline rail (#5818).
///
/// A card is drawn only while there is something on it to hear or manage. A report or the last "Hide this Margin" hides
/// every Margin of a layer but leaves the layer in the item's data (the loaders drop only a hidden sender's layers), so
/// before this the card stayed with "No Margins here". The layer itself stays where it was: ⋯ › "Report this link",
/// playback settings and Show again read the item's full list, and Show again brings the card back as it was.
public enum FriendLayerCards {
    /// The live layers of `layers` that still have a card: one with a Margin the listener can see, a Listening Map from
    /// that friend, a stop set (#5475, which keeps its own card), an answer through one of `replyBoxes` that is still
    /// open, or no entry in `records` at all. A Listening Map and a no-records layer are kept on purpose, as
    /// `OwnMarginEchoes.friendMargins` keeps a layer that never held Margins.
    ///
    /// An open box's answer keeps its card because the card's About is the only place "Stop answers through this link"
    /// and "Report this answer" are drawn (`ReplyBoxCardActions`): without it the box stays open with no way to close
    /// it. Once the box is stopped, or the server has ended it, nothing more can arrive and the card goes like any other.
    public static func shown(
        _ layers: [ImportedCommentaryLayer], records: [String: [ImportedCommentaryInterjection]],
        replyBoxes: [ReplyBoxRecord] = []
    ) -> [ImportedCommentaryLayer] {
        layers.filter { layer in
            guard layer.deletedAt == nil else { return false }
            guard let margins = records[layer.id] else { return true }
            return !margins.isEmpty || !(layer.listeningMapProposals ?? []).isEmpty || layer.isStopLayer
                || answersCanStillArrive(on: layer.id, replyBoxes: replyBoxes)
        }
    }

    /// Whether `layerId` came through a reply box that can still take answers, so its card holds "Stop answers".
    public static func answersCanStillArrive(on layerId: String, replyBoxes: [ReplyBoxRecord]) -> Bool {
        guard let record = ReplyBoxActions.answer(carrying: layerId, in: replyBoxes)?.record else { return false }
        return !record.closed && !record.ended
    }
}
