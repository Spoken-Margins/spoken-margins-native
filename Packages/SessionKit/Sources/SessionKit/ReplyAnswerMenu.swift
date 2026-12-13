import Foundation

/// The item ⋯ menu's place for a friend's answer that came through one of this phone's reply boxes (#5818, #4675).
///
/// "Report this answer" and "Stop answers through this link" are drawn in the answer's card About
/// (`ReplyBoxCardActions`). A card goes with its last visible Margin (`FriendLayerCards`), so a reported answer, or one
/// whose last Margin was hidden, has no card. The ⋯ menu offers both controls too, the way it already offers
/// "Report this link" beside a link's card (`ShareLinkReport.entries`), so they never depend on a card being there.
public enum ReplyAnswerMenu {
    /// One answer's section in the ⋯ menu.
    public struct Entry: Equatable, Identifiable, Sendable {
        /// The answer's layer id; one entry per answer.
        public let id: String
        public let boxId: String
        public let seq: Int
        /// The label the friend typed, as the card's confirm names it.
        public let senderLabel: String
        /// The section's heading: "<name>'s answer", told apart by number when two read the same.
        public let heading: String
        /// False once answers through the box are stopped; a stopped box still takes a report.
        public let canStop: Bool
        /// The controls' words, unchanged from the card's.
        public var reportTitle: String { ReplyArrivalWords.reportAnswer }
        public var stopTitle: String { ReplyArrivalWords.stopAnswers }
    }

    /// The entries for an item's live friend layers, in the item's order: every layer that came through a reply box the
    /// server hasn't ended. A deleted layer and an ended box offer nothing (a report can't be filed and nothing more can
    /// arrive), and neither does a layer that came any other way.
    public static func entries(for layers: [ImportedCommentaryLayer], replyBoxes: [ReplyBoxRecord]) -> [Entry] {
        let found: [(layer: ImportedCommentaryLayer, record: ReplyBoxRecord, seq: Int)] = layers.compactMap { layer in
            guard layer.deletedAt == nil,
                  let answer = ReplyBoxActions.answer(carrying: layer.id, in: replyBoxes),
                  !answer.record.ended else { return nil }
            return (layer, answer.record, answer.seq)
        }
        let headings = found.map { "\(ReplyArrivalWords.friendName($0.layer.displayLabel))\u{2019}s answer" }
        let totals = headings.reduce(into: [String: Int]()) { $0[$1, default: 0] += 1 }
        var uses: [String: Int] = [:]
        return zip(found, headings).map { answer, heading in
            var heading = heading
            if totals[heading, default: 0] > 1 {
                uses[heading, default: 0] += 1
                heading += " (\(uses[heading, default: 0]))"
            }
            return Entry(
                id: answer.layer.id, boxId: answer.record.boxId, seq: answer.seq,
                senderLabel: SharedPacketArrival.snapshotSenderLabel(answer.layer.displayLabel), heading: heading, canStop: !answer.record.closed
            )
        }
    }
}
