import Foundation
import SessionKit

/// What the club row, screen and Post sheet read from the model (#1799). The rules live in SessionKit (`ClubFeed`);
/// this only maps the model's rows into them.
extension Gate1AppModel {
    /// The listener's own Margins, as the Post rules see them.
    var clubOwnMargins: [ClubFeed.OwnMargin] {
        marginRows.map { row in
            ClubFeed.OwnMargin(
                marginId: row.interjection.id,
                itemId: row.interjection.itemId,
                createdAt: row.interjection.createdAt,
                canShare: MarginPlacePresentation.offersShare(row.interjection),
                sharedDigests: Set((row.interjection.sharedAs ?? []).map(\.packageDigest))
            )
        }
    }

    /// One club's friends' Margins and faces, from the shared rows the loaders already filtered for hidden senders.
    func clubPresentation(_ record: ClubRecord) -> ClubPresentation {
        ClubPresentation(record: record, sharedRows: sharedMarginRows, hidden: hiddenSenders.current)
    }
}
