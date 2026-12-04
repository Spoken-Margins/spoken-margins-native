import Foundation

/// Every Margin a friend sent on an item that the listener hasn't heard, whether or not it can play yet (#5351, #5400).
///
/// `SharedMarginReview.entries` keeps only the Margins the review can place and play. The opened notice and the item
/// screen's intro need the rest too: opening the item is what the mark says, and a friend who opened a link should
/// see who sent it even when none of its Margins can play at their place. Both read this one list. The listener's own
/// Margins that came back in a packet don't count (#4697), the same rule the review uses.
public enum FriendUnheardMargins {
    /// One unheard Margin, with the facts the intro words it from.
    public struct Margin: Equatable, Sendable {
        public let layer: ImportedCommentaryLayer
        public let interjection: ImportedCommentaryInterjection
        public let waitingMargin: ItemListeningChoices.WaitingMargin

        /// The same identity as `SharedMarginReview.Entry.marginId`.
        public var marginId: String { SharedMarginReview.marginId(layerId: layer.id, interjectionId: interjection.id) }
    }

    /// In layer order, then record order. Layers from hidden senders never reach here: the loaders drop them.
    public static func waiting(
        layers: [ImportedCommentaryLayer], records: [String: [ImportedCommentaryInterjection]], ownMargins: [Interjection] = []
    ) -> [Margin] {
        let own = OwnMarginEchoes.identities(of: ownMargins)
        // Reply facts the way the review works them out for its entries, so "Replies from Ana" reads the same either way.
        let contexts = SharedMarginReview.replyContexts(layers: layers, records: records, ownMargins: ownMargins)
        return layers.flatMap { layer in
            OwnMarginEchoes.withoutEchoes(records[layer.id] ?? [], in: layer, ownIdentities: own)
                .filter(\.isNewToListener)
                .map { Margin(layer: layer, interjection: $0, waitingMargin: .init($0, in: layer, replyContext: contexts[$0.id])) }
        }
    }

    /// The unheard Margins the intro says can't play at their place: those not among `playable` (the review's entries
    /// that can play), on layers the review would use (`SharedMarginPrompts.isLayerOn`). A layer the listener switched
    /// off has nothing to introduce, and a layer from another copy of the source gives no intro (#3788): its Margins
    /// weren't left "in this episode".
    public static func notPlayable(_ waiting: [Margin], besides playable: [SharedMarginReview.Entry]) -> [Margin] {
        let playing = Set(playable.map(\.marginId))
        return waiting.filter { SharedMarginPrompts.isLayerOn($0.layer) && !playing.contains($0.marginId) }
    }
}
