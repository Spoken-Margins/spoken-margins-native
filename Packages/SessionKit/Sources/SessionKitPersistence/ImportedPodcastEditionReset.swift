import Foundation
import SessionKit

extension SQLiteSessionStore {
    /// Resets imported podcast placements made on another edition of the listener's file, before a placement
    /// pass on `editionSHA256` writes new ones. A position in the old file can be wrong in the new one, so the
    /// reset Margins don't play until the pass places them; the screen shows them as being placed (#872).
    /// Moved unchanged from the app model.
    public func invalidateImportedPodcastPlacements(itemId: String, editionSHA256 digest: String) throws {
        // One transaction, so a layer read here is not saved over a change another thread made to it meanwhile (#3601).
        try withSessionTransaction { try invalidateImportedPodcastPlacementsUnderWriteLock(itemId: itemId, editionSHA256: digest) }
    }

    private func invalidateImportedPodcastPlacementsUnderWriteLock(itemId: String, editionSHA256 digest: String) throws {
        for var layer in try loadImportedCommentaryLayers(itemId: itemId)
        where layer.deletedAt == nil && layer.itemIdentity.itemType == .podcast
            && layer.resolvedRecipientEditionSHA256 != digest
            // A podcast taster's stop is placed by its own time, not by an edition's transcript (#6491).
            && !PodcastTasterStops.isTimePlaced(layer) {
            let notes = try loadImportedCommentaryInterjections(layerId: layer.id)
            // Nor is a set with a stop heard in the listener's copy (#6505): a reset would drop the heard time.
            if notes.contains(where: { StopHearing.isHeard($0.resolution) }) { continue }
            layer.sourceResolutionStatus = .pending
            layer.resolvedRecipientEditionSHA256 = nil
            try saveImportedCommentaryLayer(layer)
            for var note in notes {
                note.resolution = ImportedAnchorResolution(evidenceClass: .unresolved)
                try saveImportedCommentaryInterjection(note)
            }
        }
        if let projection = try loadResolvedListeningMapProjection(itemId: itemId),
           projection.recipientEditionSHA256 != digest {
            try saveResolvedListeningMapProjection(ResolvedListeningMapProjection(
                id: projection.id, itemId: itemId, proposalId: projection.proposalId,
                recipientEditionSHA256: digest, points: [], intervals: []))
        }
    }
}
