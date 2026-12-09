import Foundation
import SessionKit
import SessionKitSharing
#if canImport(AVFoundation)
import AVFoundation
#endif

/// The packet half of Share (#1799): the steps of `exportSharedInterjections` that turn reviewed drafts into a written
/// `.spokenmargins` archive, taking every input explicitly. Share calls them with exactly what it read before
/// (`sharingState.drafts`, `selectedItem`, `HiddenSendersController.phoneSenderID()`), so its packet is unchanged; a
/// club post (`buildClubPacket`) calls the same steps with its own Margins and the club's sender id. The sheet's state,
/// the store writes and the result on the model stay with each caller.
@MainActor
enum SharePacketBuilder {
    /// What the drafts become in a packet: one revision and one selection per draft, and the acoustic evidence their
    /// anchors name.
    struct Selections {
        let selections: [ReviewedInterjectionSelection]
        let revisions: [InterjectionShareRevision]
        let machineEvidence: [ReviewedMachineEvidenceAsset]
    }

    /// One revision and selection per draft, in draft order (`margin-0001`, …). `originalVoice` gives a draft's own
    /// recording and its length (`shareOriginalVoice(of:durations:)`); a voice the draft sends that can't be found or
    /// opened fails the whole packet rather than going without it.
    static func selections(
        for drafts: [ShareInterjectionDraft],
        item: Item,
        includesAcousticEvidence: Bool,
        isNativeAudio: Bool,
        mediaChapters: [MediaTimelineChapter],
        originalVoice: (ShareInterjectionDraft) -> (url: URL, durationMs: Int)?,
        landmarkClips: (ShareInterjectionDraft) -> LandmarkClipPair? = { _ in nil }
    ) throws -> Selections {
        var machineEvidence: [ReviewedMachineEvidenceAsset] = []
        var selections: [ReviewedInterjectionSelection] = []
        var revisions: [InterjectionShareRevision] = []

        for (index, draft) in drafts.enumerated() {
            let revisionID = "share-revision-\(UUID().uuidString.lowercased())"
            let cleanedPath = draft.representationChoice == .cleaned ? draft.cleanedAudioURL?.path : nil
            let revision = InterjectionShareRevision(
                id: revisionID,
                interjectionId: draft.interjection.id,
                itemId: draft.interjection.itemId,
                sessionId: draft.interjection.sessionId,
                createdAt: Date(),
                approvedTranscript: draft.approvedTranscript.trimmingCharacters(in: .whitespacesAndNewlines),
                cleanedAudioPath: cleanedPath,
                cleanedAudioDurationMs: draft.representationChoice == .cleaned ? draft.cleanedAudioDurationMs : nil,
                decisions: draft.cleanup?.decisions ?? [],
                anchorBefore: draft.anchorBefore,
                anchorAfter: draft.anchorAfter,
                status: .senderApproved,
                // Remembered so the next share of this Margin starts from it (#3472); a recording has no choice.
                sentReadAloud: draft.representationChoice == .textOnly ? draft.readAloud : nil,
                // Likewise the run-up length the packet writes (#4171), so a later 20 s choice knows to say so.
                sentLeadInMs: draft.leadInToWrite
            )
            revisions.append(revision)

            let evidence = includesAcousticEvidence
                ? (draft.interjection.podcastAnchorEvidence ?? []).filter { FileManager.default.fileExists(atPath: $0.localPath) }
                : []
            machineEvidence.append(contentsOf: evidence.map {
                ReviewedMachineEvidenceAsset(
                    id: $0.id,
                    path: "assets/evidence/\($0.id).shazamsignature",
                    sourceURL: URL(fileURLWithPath: $0.localPath),
                    durationMs: $0.durationMs,
                    anchorOffsetMs: $0.anchorOffsetMs,
                    provenance: ($0.provenance ?? .exactLocalPlaybackEdition).rawValue
                )
            })
            let anchor = SharedMarginExport.anchor(
                for: draft.interjection,
                item: item,
                isNativeAudio: isNativeAudio,
                mediaChapters: mediaChapters,
                machineEvidenceAssetIds: evidence.map(\.id)
            )
            let representation: ReviewedRepresentationSelection
            switch draft.representationChoice {
            case .original:
                guard let voice = originalVoice(draft) else {
                    throw SessionKitError.persistenceFailed("selected_original_margin_audio_unavailable")
                }
                representation = .originalAudio(sourceURL: voice.url, durationMs: voice.durationMs)
            case .cleaned:
                guard let url = draft.cleanedAudioURL else {
                    throw SessionKitError.persistenceFailed("selected_cleaned_margin_audio_unavailable")
                }
                representation = .cleanedAudio(sourceURL: url)
            case .textOnly:
                representation = .textOnly
            }
            selections.append(ReviewedInterjectionSelection(
                packageScopedId: String(format: "margin-%04d", index + 1),
                revision: revision,
                anchor: anchor,
                representation: representation, replyTo: draft.interjection.replyTo,
                readAloud: draft.readAloud,
                turnsReadAloudBackOn: draft.readAloud && draft.previousReadAloud == false,
                leadInMs: draft.leadInMs,
                previousLeadInMs: draft.previousLeadInMs,
                // The open landmark clips go where the acoustic evidence goes, and only for a podcast Margin (#6017).
                landmarkClips: includesAcousticEvidence && isNativeAudio && anchor.mediaTimeMs != nil ? landmarkClips(draft) : nil
            ))
        }
        return Selections(selections: selections, revisions: revisions, machineEvidence: machineEvidence)
    }

    /// The fingerprint spine's landmark signatures that no Margin already carries, from the item's episode map folder.
    static func appendSpineEvidence(
        _ spine: EditionFingerprintSpineArtifact,
        in directory: URL,
        to machineEvidence: inout [ReviewedMachineEvidenceAsset]
    ) {
        let existingEvidenceIDs = Set(machineEvidence.map(\.id))
        for landmark in spine.landmarks where !existingEvidenceIDs.contains(landmark.signatureAssetId) {
            let url = directory.appending(path: "\(landmark.signatureAssetId).shazamsignature")
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            machineEvidence.append(ReviewedMachineEvidenceAsset(
                id: landmark.signatureAssetId,
                path: "assets/evidence/\(landmark.signatureAssetId).shazamsignature",
                sourceURL: url,
                durationMs: max(1, landmark.sourceMediaEndMs - landmark.sourceMediaStartMs),
                anchorOffsetMs: 0,
                provenance: landmark.provenance.rawValue
            ))
        }
    }

    /// The item's current map proposal, as much of it as the packet may carry: a source not marked public keeps its
    /// model-written scenes on this phone (#3449). Share makes the same call itself.
    static func mapProposals(
        _ proposals: [PortableListeningMapProposalArtifact], currentProposalID: String?, for item: Item,
        mediaChapters: [MediaTimelineChapter]
    ) -> [PortableListeningMapProposalArtifact] {
        SharedMarginExport.mapProposals(proposals, currentProposalID: currentProposalID, for: item, mediaChapters: mediaChapters)
    }

    /// The packet's manifest and assets, before any voice is re-encoded. `senderID` is the id a friend can hide: the
    /// phone's own for Share (#2846), the club's for a club post.
    static func prepare(
        packageID: String,
        itemIdentity: SharedItemIdentity,
        itemTransport: ReviewedItemTransportSelection,
        selections: [ReviewedInterjectionSelection],
        mapProposals: [PortableListeningMapProposalArtifact],
        localSourceTexts: [String],
        fingerprintSpines: [EditionFingerprintSpineArtifact],
        phraseSketches: [TranscriptPhraseSketchArtifact],
        machineEvidence: [ReviewedMachineEvidenceAsset],
        senderDisplayLabel: String,
        senderID: String?
    ) throws -> PreparedSpokenMarginsPackage {
        try SpokenMarginsPackageBuilder.prepare(
            packageId: packageID,
            createdAt: Date(),
            item: itemIdentity,
            itemTransportSelection: itemTransport,
            selections: selections,
            mapProposals: mapProposals, localSourceTexts: localSourceTexts,
            fingerprintSpines: fingerprintSpines,
            phraseSketches: phraseSketches,
            machineEvidence: machineEvidence,
            senderDisplayLabel: senderDisplayLabel.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            senderID: senderID
        )
    }

    /// Re-encodes each Margin voice and writes the archive to `destination`, creating `directory`. Each voice goes out
    /// as HE-AAC mono at 24 kbps, re-encoded here and never at recording time; the recording stays as it was. A voice
    /// that can't be re-encoded goes as recorded (#3218), never left out. The archive reads every asset and zips it
    /// off the main thread; the write creates the folder itself, atomically (#2510).
    static func writeArchive(
        _ package: PreparedSpokenMarginsPackage,
        packageID: String,
        directory: URL,
        destination: URL
    ) async throws -> (manifest: SpokenMarginsPackageManifest, audioReport: SharedMarginAudioCompressionReport) {
        let audioStaging = FileManager.default.temporaryDirectory
            .appending(path: "SharedPacketAudio-\(packageID)", directoryHint: .isDirectory)
        let (smallPackage, audioReport) = await SharedMarginAudioCompression.compressed(
            package, workingIn: audioStaging, using: AVFoundationMarginAudioTranscoder())
        let writtenManifest: SpokenMarginsPackageManifest
        do {
            writtenManifest = try await Gate1AppModel.offMain {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                return try SpokenMarginsPackageArchive.write(smallPackage, to: destination)
            }
        } catch {
            await Gate1AppModel.removeOffMain(audioStaging)
            throw error
        }
        await Gate1AppModel.removeOffMain(audioStaging)
        return (writtenManifest, audioReport)
    }
}
