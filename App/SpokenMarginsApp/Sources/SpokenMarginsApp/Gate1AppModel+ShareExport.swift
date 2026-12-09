import Combine
import Foundation
import Security
import SessionKit
import SessionKitAI
import SessionKitAudio
import SessionKitSharing
import SessionKitSupertonic
import SessionKitPersistence
import SessionKitFeeds
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(PDFKit)
import PDFKit
#endif

extension Gate1AppModel {
    /// Builds the packet for the included drafts. The Margin voice files' durations are read, and the whole archive
    /// is written, off the main thread (#2510, #2256); everything else stays on it, and the result lands on the
    /// model exactly as before. A second call while one is running does nothing. Returns the packet's file, or nil
    /// when none was written by this call (the reason, when there is one, is in `sharingState.errorMessage`).
    @discardableResult
    func exportSharedInterjections(presentsReadySheet: Bool = true) async -> URL? {
        guard !sharingState.isExporting else { return nil }
        // A packet never carries a voice that is still being made (#4647): the sheet waits for it before it asks. Voices
        // the packet doesn't need (a left-out Margin, one set to As recorded or Words only) don't hold it.
        if case .waiting(let count) = shareSendReadiness {
            sharingState.errorMessage = ShareReviewCardWords.waiting(count: count)
            return nil
        }
        // A Margin with no place never goes in a packet, whatever its switch says (#4233).
        let (drafts, omission) = SharedMarginTextRequirement.shareable(
            ShareableMargins.filter(sharingState.drafts.filter(\.isIncluded), margin: \.interjection), text: \.approvedTranscript)
        guard !drafts.isEmpty else {
            sharingState.errorMessage = omission ?? "Select at least one Margin with reviewed text."
            return nil
        }
        sharingState.isExporting = true
        sharingState.errorMessage = nil
        // The settings are read once, before the first suspension, so a toggle changed mid-build cannot mix into this packet.
        let includesAcousticEvidence = sharingState.includesAcousticEvidence
        let isAppAuthoredItem = sharingState.isAppAuthoredItem
        let confirmsPrivateSharingRights = sharingState.confirmsPrivateSharingRights
        let senderDisplayLabel = sharingState.senderDisplayLabel
        // Open each included voice Margin's audio header away from main. Only the paths resolve here.
        let startedItemID = selectedItem.id
        let originalVoiceURLs = drafts.compactMap { draft -> URL? in
            guard draft.representationChoice == .original else { return nil }
            return shareOriginalVoiceURL(draft)
        }
        let originalVoiceDurations = await Self.audioDurationsMs(of: originalVoiceURLs)
        guard selectedItem.id == startedItemID else { // the listener moved to another item while the headers were read
            sharingState.isExporting = false
            return nil
        }
        var prepared: PreparedSpokenMarginsPackage?
        do {
            let store = try requireStore()
            // The share tap: look at the source's public copy first, so a public source's map goes with the packet (#3449).
            // A short wait; offline or slower means no mark for this share, and the next tap tries again.
            await PublicSourceChecks.ensureMark(itemId: startedItemID, store: store, timeout: PublicSourceChecks.shareTimeout)
            guard selectedItem.id == startedItemID else { // the listener moved to another item during the check
                sharingState.isExporting = false
                return nil
            }
            // The item, its map, fingerprint spine, phrase sketch and stored transcript words are read together,
            // away from main (#2506); the transcript alone is several MB for a mapped podcast.
            let source = try await StoreReader(store).read(priority: .userInitiated) {
                try $0.sharedPacketSource(itemId: startedItemID, includesFingerprintSpine: includesAcousticEvidence)
            }
            guard selectedItem.id == startedItemID else { // the listener moved to another item while the store was read
                sharingState.isExporting = false
                return nil
            }
            let item = source.item
            let itemIdentity = sharedItemIdentity(for: item, drafts: drafts)
            let itemTransport = SharedMarginExport.itemTransport(item: item, identity: itemIdentity, isAppAuthored: isAppAuthoredItem, confirmsPrivateRights: confirmsPrivateSharingRights)
            // The packet half is `SharePacketBuilder`, shared with a club post (#1799); Share passes what it always read.
            let landmarkClips = await savedLandmarkClips(for: drafts)
            let built = try SharePacketBuilder.selections(
                for: drafts,
                item: item,
                includesAcousticEvidence: includesAcousticEvidence,
                isNativeAudio: selectedItem.isNativeAudio,
                mediaChapters: selectedItem.mediaChapters,
                originalVoice: { self.shareOriginalVoice(of: $0, durations: originalVoiceDurations) },
                landmarkClips: { landmarkClips[$0.interjection.id] }
            )
            var machineEvidence = built.machineEvidence
            let selections = built.selections
            let revisions = built.revisions

            let mapProposals = SharedMarginExport.mapProposals(
                source.mapProposals,
                currentProposalID: source.currentMapProposalId,
                for: item,
                mediaChapters: selectedItem.mediaChapters
            )
            let fingerprintSpines = source.fingerprintSpine.map { [$0] } ?? []
            let phraseSketches = source.phraseSketch.map { [$0] } ?? []
            if let spine = fingerprintSpines.first {
                let directory = try episodeMapDirectory(itemId: item.id)
                SharePacketBuilder.appendSpineEvidence(spine, in: directory, to: &machineEvidence)
            }

            let packageID = "package-\(UUID().uuidString.lowercased())"
            let package = try SharePacketBuilder.prepare(
                packageID: packageID,
                itemIdentity: itemIdentity,
                itemTransport: itemTransport,
                selections: selections,
                mapProposals: mapProposals,
                localSourceTexts: source.localSourceTexts,
                fingerprintSpines: fingerprintSpines,
                phraseSketches: phraseSketches,
                machineEvidence: machineEvidence,
                senderDisplayLabel: senderDisplayLabel,
                senderID: HiddenSendersController.phoneSenderID() // a friend can hide this sender (#2846)
            )
            prepared = package
            let directory = try applicationSupportDirectory()
                .appending(path: "SpokenMargins/SharedPackages", directoryHint: .isDirectory)
            let destination = directory.appending(path: "\(SharedMarginExport.fileName(item.title))-\(packageID.suffix(8)).spokenmargins")
            // Each Margin voice is re-encoded (#3218) and the archive written off the main thread (#2510).
            let (writtenManifest, audioReport) = try await SharePacketBuilder.writeArchive(
                package, packageID: packageID, directory: directory, destination: destination)
            // The revisions are saved in one background step (#2509), only once the packet is written: they are what the
            // next share of each Margin starts from (`sentLeadInMs`, `sentReadAloud`), so a failed write must not leave
            // one behind saying a length or a reading choice went out when it never did (#4171, the 4a audit).
            let revisionsToSave = revisions
            do {
                // One transaction, so a save that fails part way leaves none behind for the deleted packet.
                try await StoreReader(store).read { store in
                    try store.withSessionTransaction {
                        for revision in revisionsToSave { try store.saveInterjectionShareRevision(revision) }
                    }
                }
            } catch {
                await Self.removeOffMain(destination) // a packet with no saved revisions would be a share with no record
                throw error
            }
            diagnostics["lastSharedPackageAudio"] = "reencoded=\(audioReport.compressedCount);as_recorded=\(audioReport.keptOriginalCount);failed=\(audioReport.failedCount);bytes=\(audioReport.originalBytes)->\(audioReport.sentBytes)"
            let exportedSelections = selections
            // The export is recorded in one background transaction (#2509).
            try? await StoreReader(store).read { try SpokenMarginsPackageExportRecord.recordExport(manifest: writtenManifest, selections: exportedSelections, repository: $0) } // replies link back through the recorded identity; the share still succeeds without it (#473)
            refreshMarginRowsInBackground(forItem: item.id) // the rows now carry the packet identity, so a reply that comes back finds its parent (#3353)
            listeningSignals.export(itemId: item.id, packetId: packageID, marginCount: drafts.count, packetURL: destination)
            UserDefaults.standard.set(senderDisplayLabel, forKey: "sharingSenderDisplayLabel")
            sharedSpokenMarginsPackageURL = destination
            sharingState.isExporting = false
            if presentsReadySheet {
                isSharingInterjectionsPresented = false
                isSharedSpokenMarginsPackagePresented = true
            }
            diagnostics["lastSharedPackage"] = "margins=\(drafts.count);evidence=\(machineEvidence.count);map=\(mapProposals.isEmpty ? "preparing_or_unavailable" : "included")"
            if let omission { reportWarning(omission) }
            return destination
        } catch {
            sharingState.isExporting = false
            let failure = SharedPacketExportFailure(error: error, prepared: prepared)
            sharingState.errorMessage = failure.listenerMessage
            diagnostics["lastSharedPackageFailure"] = failure.diagnostic
            return nil
        }
    }

    /// A draft's own recording file, wherever its container is now; nil when it has none or the file is gone.
    func shareOriginalVoiceURL(_ draft: ShareInterjectionDraft) -> URL? {
        return draft.interjection.audioPath.flatMap(resolvedInterjectionAudioURL(for:))
    }

    /// A draft's own recording with the length read for it before the build (`audioDurationsMs`); nil when either is
    /// missing, which fails the packet rather than sending the Margin without its voice.
    func shareOriginalVoice(of draft: ShareInterjectionDraft, durations originalVoiceDurations: [URL: Int]) -> (url: URL, durationMs: Int)? {
        guard let url = draft.interjection.audioPath.flatMap(resolvedInterjectionAudioURL(for:)),
              let duration = originalVoiceDurations[url] else {
            return nil
        }
        return (url, duration)
    }

    func sharedItemIdentity(
        for item: Item,
        drafts: [ShareInterjectionDraft]
    ) -> SharedItemIdentity {
        SharedItemIdentityBuilder.exportIdentity(
            for: item,
            draftEditionDigests: drafts.map(\.interjection.sourceExactEditionSHA256),
            localAudioDigest: localAudiobookDigest(for: item)
        )
    }

    /// Mirrors the link the packet builder keeps, so the share screen never promises a private feed link (#168) or a
    /// restricted episode's audio or feed link (#5340).
    func secureSharedItemURL<Fields: LibraryItemFields>(for item: Fields) -> String? {
        AutomaticSourceAccess.sendableLink(
            item.externalReference.flatMap(SharedItemIdentityBuilder.normalizedSharingURL)
                ?? item.media?.url.flatMap(SharedItemIdentityBuilder.normalizedSharingURL),
            of: item
        )
    }

    func sharedItemType<Fields: LibraryItemFields>(for item: Fields) -> SharedItemType {
        SharedPacketItemMatcher.itemType(for: item)
    }

    /// Deletes a scratch folder away from the main thread; a folder that is already gone is fine.
    nonisolated static func removeOffMain(_ url: URL) async {
        await Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: url) }.value
    }

    /// The length of each audio file, by URL; a file that will not open is left out. Opens each header off the main thread.
    nonisolated static func audioDurationsMs(of urls: [URL]) async -> [URL: Int] {
        guard !urls.isEmpty else { return [:] }
        return await Task.detached(priority: .userInitiated) { () -> [URL: Int] in
            var durations: [URL: Int] = [:]
            for url in urls {
                guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else { continue }
                durations[url] = max(1, Int((Double(file.length) / file.processingFormat.sampleRate * 1_000).rounded()))
            }
            return durations
        }.value
    }
}
