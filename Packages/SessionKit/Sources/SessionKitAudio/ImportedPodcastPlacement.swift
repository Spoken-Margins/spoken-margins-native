import Foundation
import SessionKit

/// The rules that place an imported podcast Margin on the listener's copy of the episode, and that say
/// what a layer's Margins add up to. The app's placement pass reads the evidence files, runs the acoustic
/// and map resolvers and saves the result. These functions take what it found and decide.
public enum ImportedPodcastPlacement {
    /// The transcript step's algorithm version when the pass has no transcript to read. Persisted with
    /// the resolution, so it must not change.
    public static let missingTranscriptAlgorithmVersion = "podcast-transcript-anchor.v1"

    /// The layers a placement pass works on, each with its Margins (`ImportedPodcastPlacementPolicy` holds the rule).
    public static func podcastLayerRecords(
        layers: [ImportedCommentaryLayer],
        loadRecords: (ImportedCommentaryLayer) -> [ImportedCommentaryInterjection]?
    ) -> [(ImportedCommentaryLayer, [ImportedCommentaryInterjection])] {
        ImportedPodcastPlacementPolicy.podcastLayerRecords(layers: layers, loadRecords: loadRecords)
    }

    /// Whether reading the recipient's audio into a transcript could still place this Margin: it is not
    /// placed inline yet and its sender context has enough words to match.
    public static func recordNeedsTranscript(_ record: ImportedCommentaryInterjection) -> Bool {
        !PodcastAnchorFusionResolver.isInlinePlacement(record.resolution)
            && PodcastTranscriptAnchorResolver.hasUsableContext(record.anchorEvidence)
    }

    /// Turns the transcript and acoustic evidence for one layer's Margins into one placement each. The
    /// order is part of the rule: fuse each Margin, drop contradictions, interpolate between the verified
    /// ones, drop contradictions again, and last let an edition rejection override everything. Margins
    /// that sent only a clock time are not placed here: that call needs the placements the layer will
    /// actually hold, so `apply` makes it after merging this pass with what earlier passes kept (#3041).
    public static func fuse(
        queries: [PodcastPortableAnchorQuery],
        records: [ImportedCommentaryInterjection],
        acoustic: [String: ImportedAnchorResolution],
        recipientTranscript: TranscriptTimeline?
    ) -> [String: ImportedAnchorResolution] {
        fuseEvidence(
            queries: queries, records: records, acoustic: acoustic, recipientTranscript: recipientTranscript)
    }

    /// How far a placed Margin may sit from its sender's time before it says the two copies' clocks differ.
    /// Acoustic matches land within about a second of the true spot on the same file; an inserted or swapped
    /// advert moves everything after it by tens of seconds.
    public static let clockAgreementToleranceMs = 2_000

    /// Places the Margins that sent nothing to find their spot by, only the sender's clock time, at that time,
    /// as an approximate `timestampFallback` (#3041). The web app's packets are all like this: it streams the
    /// episode, so it has no bytes to fingerprint or hash. Left unplaced, such a Margin never played during
    /// playback, only when tapped, which plays it at the same time (`SharedMarginPlaybackPosition`, #158).
    /// "Unplaced moments play at the sender's time, labelled 'about here'. Never silently wrong."
    /// (`docs/design/sharing-with-a-friend.md`).
    ///
    /// `resolutions` are the placements the layer will hold after the pass: this pass's proposals merged
    /// with the verified placements earlier passes kept (`apply` does that first). Only the Margins in
    /// `candidates` are placed; every Margin's resolution counts as evidence about the clock.
    ///
    /// Only when nothing says the clock is wrong:
    /// - no Margin was found on a different edition (an edition rejection);
    /// - every Margin of the layer that is placed sits within `clockAgreementToleranceMs` of its
    ///   sender's time, so the two copies' clocks agree wherever there is evidence;
    /// - the sender's time falls inside the listener's copy, when its length is known.
    /// A Margin that sent evidence and wasn't found, or is ambiguous, keeps that answer.
    public static func placingClockOnlyMargins(
        _ resolutions: [String: ImportedAnchorResolution],
        records: [ImportedCommentaryInterjection],
        layer: ImportedCommentaryLayer,
        recipientDurationMs: Int?,
        candidates: Set<String>
    ) -> [String: ImportedAnchorResolution] {
        guard layer.itemIdentity.itemType == .podcast, layer.sourceResolutionStatus != .wrongSource,
              !resolutions.values.contains(where: PodcastAcousticAnchorResolver.isEditionRejection) else {
            return resolutions
        }
        let clocksDisagree = records.contains { record in
            guard let resolution = resolutions[record.packageScopedId],
                  PodcastAnchorFusionResolver.isInlinePlacement(resolution), !resolution.isAmbiguous,
                  let placed = resolution.localMediaTimeMs, let sender = record.anchorEvidence.mediaTimeMs else {
                return false
            }
            return abs(placed - sender) > clockAgreementToleranceMs
        }
        guard !clocksDisagree else { return resolutions }
        var result = resolutions
        for record in records where candidates.contains(record.packageScopedId) {
            guard let resolution = resolutions[record.packageScopedId],
                  resolution.evidenceClass == .unresolved, !resolution.isAmbiguous,
                  !record.sentPositionEvidence(in: layer),
                  let sender = record.anchorEvidence.mediaTimeMs, sender >= 0 else { continue }
            if let recipientDurationMs, recipientDurationMs > 0, sender >= recipientDurationMs { continue }
            result[record.packageScopedId] = ImportedAnchorResolution(
                evidenceClass: .timestampFallback,
                localMediaTimeMs: sender,
                algorithmVersion: clockOnlyAlgorithmVersion
            )
        }
        return result
    }

    /// Persisted with a clock-only placement, so it must not change.
    public static let clockOnlyAlgorithmVersion = "podcast-anchor-sender-clock.v1"

    private static func fuseEvidence(
        queries: [PodcastPortableAnchorQuery],
        records: [ImportedCommentaryInterjection],
        acoustic: [String: ImportedAnchorResolution],
        recipientTranscript: TranscriptTimeline?
    ) -> [String: ImportedAnchorResolution] {
        let monotonicResolutions = PodcastAnchorFusionResolver.enforcingMonotonicOrder(
            queries: queries,
            resolutions: Dictionary(uniqueKeysWithValues: records.map { record in
                let transcriptResolution = recipientTranscript.map {
                    PodcastTranscriptAnchorResolver.resolve(
                        anchor: record.anchorEvidence,
                        recipientTimeline: $0
                    )
                } ?? ImportedAnchorResolution(
                    evidenceClass: .unresolved,
                    algorithmVersion: missingTranscriptAlgorithmVersion
                )
                let acousticResolution = acoustic[record.packageScopedId]
                    ?? ImportedAnchorResolution(evidenceClass: .unresolved)
                return (
                    record.packageScopedId,
                    PodcastAnchorFusionResolver.fuse(
                        transcript: transcriptResolution,
                        acoustic: acousticResolution
                    )
                )
            })
        )
        let projectedResolutions = PodcastAnchorFusionResolver.interpolatingBetweenVerifiedAnchors(
            queries: queries,
            resolutions: monotonicResolutions
        )
        return PodcastAnchorFusionResolver.enforcingEditionRejection(
            acoustic: acoustic,
            resolutions: PodcastAnchorFusionResolver.enforcingMonotonicOrder(
                queries: queries,
                resolutions: projectedResolutions
            )
        )
    }

    /// Stores a pass's placements on the layer's Margins and records which file they were made for. A
    /// verified placement on the same known file survives a result that finds no place (see
    /// `PodcastAnchorFusionResolver.preservingVerifiedPlacement`). A kept placement then counts in the sender's order
    /// against this pass's new ones (`withdrawingOrderConflicts`). Then the Margins that sent only a
    /// clock time are placed, or left unplaced, against the placements as they are after that merge
    /// (`placingClockOnlyMargins`), so a placement kept from an earlier pass counts as evidence about the
    /// clock just as one found now does. The layer's status is worked out from the Margins as stored, not
    /// from the proposed values.
    public static func apply(
        _ placements: [String: ImportedAnchorResolution],
        to records: [ImportedCommentaryInterjection],
        layer: inout ImportedCommentaryLayer,
        recipientDigest: String,
        recipientDurationMs: Int? = nil
    ) -> [ImportedCommentaryInterjection] {
        var updated = records
        var kept: Set<String> = []
        for index in updated.indices {
            if let resolution = placements[updated[index].packageScopedId] {
                let previous = updated[index].resolution
                updated[index].resolution = PodcastAnchorFusionResolver.preservingVerifiedPlacement(
                    previous: previous, proposed: resolution,
                    previousEdition: layer.resolvedRecipientEditionSHA256,
                    currentEdition: recipientDigest)
                if updated[index].resolution == previous {
                    kept.insert(updated[index].packageScopedId)
                }
            }
        }
        let ordered = withdrawingOrderConflicts(
            Dictionary(uniqueKeysWithValues: updated.map { ($0.packageScopedId, $0.resolution) }),
            records: updated, kept: kept, candidates: Set(placements.keys))
        for index in updated.indices {
            if let resolution = ordered[updated[index].packageScopedId] { updated[index].resolution = resolution }
        }
        let clockPlaced = placingClockOnlyMargins(
            Dictionary(uniqueKeysWithValues: updated.map { ($0.packageScopedId, $0.resolution) }),
            records: updated, layer: layer, recipientDurationMs: recipientDurationMs,
            candidates: Set(placements.keys))
        for index in updated.indices where placements[updated[index].packageScopedId] != nil {
            if let resolution = clockPlaced[updated[index].packageScopedId] {
                updated[index].resolution = resolution
            }
        }
        layer.resolvedRecipientEditionSHA256 = recipientDigest
        layer.sourceResolutionStatus = layerStatus(for: updated.map(\.resolution))
        return updated
    }

    /// The order check over the placements the layer will hold (#6398): a placement kept from an earlier pass can't
    /// break the sender's order against this pass's new ones. In a reversed pair a guess goes first
    /// (`isApproximatePlacement`), then a placement this pass changed, and the one saved earlier (`kept`: stored as it
    /// was) stays; a Margin the listener placed is never withdrawn. Two placements this pass changed were already
    /// checked against each other in `fuse`. Only this pass's Margins (`candidates`) are withdrawn: a Margin it didn't
    /// look at keeps its place, as before.
    static func withdrawingOrderConflicts(
        _ resolutions: [String: ImportedAnchorResolution],
        records: [ImportedCommentaryInterjection],
        kept: Set<String>,
        candidates: Set<String>
    ) -> [String: ImportedAnchorResolution] {
        let placed = records.compactMap { record -> PodcastAnchorFusionResolver.OrderedPlacement? in
            guard let resolution = resolutions[record.packageScopedId],
                  PodcastAnchorFusionResolver.isInlinePlacement(resolution), !resolution.isAmbiguous,
                  let recipient = resolution.localMediaTimeMs,
                  let sender = record.anchorEvidence.mediaTimeMs else { return nil }
            let rank: Int?
            if resolution.evidenceClass == .recipientConfirmed || !candidates.contains(record.packageScopedId) {
                rank = nil
            } else if resolution.isApproximatePlacement {
                rank = 0
            } else {
                rank = kept.contains(record.packageScopedId) ? nil : 1
            }
            return .init(id: record.packageScopedId, sender: sender, recipient: recipient, rank: rank)
        }
        return PodcastAnchorFusionResolver.withdrawing(
            PodcastAnchorFusionResolver.orderConflicts(placed), from: resolutions)
    }

    /// What a layer's Margins add up to: resolved when every one plays inline, ambiguous when any is
    /// ambiguous, unavailable when none is on the listener's copy, otherwise context only.
    public static func layerStatus(for resolutions: [ImportedAnchorResolution]) -> ImportedSourceResolutionStatus {
        if resolutions.allSatisfy(PodcastAnchorFusionResolver.isInlinePlacement) {
            return .resolved
        } else if resolutions.contains(where: { $0.evidenceClass == .ambiguous }) {
            return .ambiguous
        } else if resolutions.allSatisfy({ $0.evidenceClass == .absentFromRecipientEdition }) {
            return .unavailable
        } else {
            return .contextOnly
        }
    }
}
