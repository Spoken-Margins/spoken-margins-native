import Foundation

/// Which of an item's imported layers get a friend's card on the item screen and the Timeline rail (#5818).
///
/// A card is drawn only while there is something on it to hear or manage. A report or the last "Hide this Margin" hides
/// every Margin of a layer but leaves the layer in the item's data (the loaders drop only a hidden sender's layers), so
/// before this the card stayed with "No Margins here". The layer itself stays where it was: ⋯ › "Report this link",
/// playback settings and Show again read the item's full list, and Show again brings the card back as it was.
public enum FriendLayerCards {
    /// The live layers of `layers` that still have a card: one with a Margin the listener can see, a Listening Map from
    /// that friend, a stop set (#5475, which keeps its own card), or no entry in `records` at all. The last two are kept
    /// on purpose as `OwnMarginEchoes.friendMargins` keeps a layer that never held Margins.
    public static func shown(
        _ layers: [ImportedCommentaryLayer], records: [String: [ImportedCommentaryInterjection]]
    ) -> [ImportedCommentaryLayer] {
        layers.filter { layer in
            guard layer.deletedAt == nil else { return false }
            guard let margins = records[layer.id] else { return true }
            return !margins.isEmpty || !(layer.listeningMapProposals ?? []).isEmpty || layer.isStopLayer
        }
    }
}
