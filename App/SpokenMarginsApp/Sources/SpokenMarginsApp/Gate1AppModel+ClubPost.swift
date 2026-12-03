import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing

/// A club post's packets (#1799, Design "Post Margins sheet"): one share packet per item from the packet half of Share
/// (`SharePacketBuilder`), with the sharing name and the club's sender id, and `sharedAs` recorded on its Margins once
/// the server took it. `ClubCoordinator.post(items:to:)` calls both.
extension Gate1AppModel {
    /// One packet for `itemId` holding those of the listener's own Margins named in `marginIds`. The Margins are read
    /// fresh from the store, start as Share's sheet starts them (their own voice, the reading and run-up choices last
    /// sent), and go through the same filters Share applies, so a Margin with no place or no words stays out. A voice
    /// that can't be opened fails the packet; one that can't be re-encoded goes as recorded. Nothing is saved here: the
    /// revisions and `sharedAs` wait for `recordClubPostShared`, after the server's `201`.
    func buildClubPacket(itemId: String, marginIds: [String], clubId: String) async throws -> ClubOutgoingPacket {
        let wanted = Set(marginIds)
        let picked = marginRows.map(\.interjection).filter { $0.itemId == itemId && wanted.contains($0.id) }
        guard !picked.isEmpty else { throw ClubPacketError.nothingToPost }
        let keys = Set(picked.map(\.sessionScopedId))
        let sessionIds = Array(Set(picked.map(\.sessionId))).sorted()
        // Share's defaults (`InterjectionSharingState`): acoustic evidence on, the welcome item the only app-authored one.
        let includesAcousticEvidence = true
        let isAppAuthoredItem = itemId == Self.welcomeSampleItemId
        let senderDisplayLabel = UserDefaults.standard.string(forKey: "sharingSenderDisplayLabel") ?? ""
        let store = try requireStore()
        // The post tap is a share tap: look at the source's public copy first, so a public source's map goes with the
        // post as it would with Share (#3449). A short wait; offline or slower means no mark, and the next post tries again.
        await PublicSourceChecks.ensureMark(itemId: itemId, store: store, timeout: PublicSourceChecks.shareTimeout)
        // Share's tap checks the source's public copy first (#3449); a post doesn't start that check (it is allowed only
        // from the callers `scripts/tests/test_public_source_check_callers.py` lists), so the map goes as the last check left it.
        let read = try await StoreReader(store).read(priority: .userInitiated) { store -> ClubPacketRead in
            var margins: [Interjection] = []
            for id in sessionIds { margins += try store.loadInterjections(sessionId: id).filter { keys.contains($0.sessionScopedId) } }
            return ClubPacketRead(
                source: try store.sharedPacketSource(itemId: itemId, includesFingerprintSpine: includesAcousticEvidence),
                margins: margins.sorted { $0.createdAt < $1.createdAt },
                lastSentReadAloud: try store.loadLastSentReadAloud(itemId: itemId),
                lastSentLeadIns: try store.loadLastSentLeadIns(itemId: itemId)
            )
        }
        let detail = try await loadItemDetailOffMain(id: itemId, store: store)
        let item = read.source.item

        // The drafts Share's sheet would start with (`prepareShareInterjections`). A Margin whose recording is gone goes
        // as words, as Share sends it.
        var drafts: [ShareInterjectionDraft] = []
        for margin in read.margins where margin.status == "active" && margin.targetType == .item {
            func draft(hasVoice: Bool) -> ShareInterjectionDraft {
                ShareInterjectionDraft.initial(
                    for: margin, isIncluded: true, hasVoice: hasVoice, itemTitle: item.title,
                    lastSentReadAloud: read.lastSentReadAloud[margin.sessionScopedId],
                    lastSentLeadInMs: read.lastSentLeadIns[margin.sessionScopedId])
            }
            let withVoice = draft(hasVoice: true)
            drafts.append(shareOriginalVoiceURL(withVoice) == nil ? draft(hasVoice: false) : withVoice)
        }
        let (shareable, _) = SharedMarginTextRequirement.shareable(
            ShareableMargins.filter(drafts.filter(\.isIncluded), margin: \.interjection), text: \.approvedTranscript)
        guard !shareable.isEmpty else { throw ClubPacketError.nothingToPost }

        let originalVoiceURLs = shareable.compactMap { draft -> URL? in
            draft.representationChoice == .original ? shareOriginalVoiceURL(draft) : nil
        }
        let originalVoiceDurations = await Self.audioDurationsMs(of: originalVoiceURLs)
        let itemIdentity = sharedItemIdentity(for: item, drafts: shareable)
        let itemTransport = SharedMarginExport.itemTransport(
            item: item, identity: itemIdentity, isAppAuthored: isAppAuthoredItem, confirmsPrivateRights: isAppAuthoredItem)
        let built = try SharePacketBuilder.selections(
            for: shareable,
            item: item,
            includesAcousticEvidence: includesAcousticEvidence,
            isNativeAudio: detail.isNativeAudio,
            mediaChapters: detail.mediaChapters,
            originalVoice: { self.shareOriginalVoice(of: $0, durations: originalVoiceDurations) }
        )
        var machineEvidence = built.machineEvidence
        let mapProposals = SharePacketBuilder.mapProposals(
            read.source.mapProposals, currentProposalID: read.source.currentMapProposalId, for: item)
        let fingerprintSpines = read.source.fingerprintSpine.map { [$0] } ?? []
        let phraseSketches = read.source.phraseSketch.map { [$0] } ?? []
        if let spine = fingerprintSpines.first {
            SharePacketBuilder.appendSpineEvidence(spine, in: try episodeMapDirectory(itemId: item.id), to: &machineEvidence)
        }
        let packageID = "package-\(UUID().uuidString.lowercased())"
        let package = try SharePacketBuilder.prepare(
            packageID: packageID,
            itemIdentity: itemIdentity,
            itemTransport: itemTransport,
            selections: built.selections,
            mapProposals: mapProposals,
            localSourceTexts: read.source.localSourceTexts,
            fingerprintSpines: fingerprintSpines,
            phraseSketches: phraseSketches,
            machineEvidence: machineEvidence,
            senderDisplayLabel: senderDisplayLabel,
            senderID: HiddenSendersKeeper.clubSenderID(clubId: clubId) // a member can hide this club's sender
        )

        // The archive is written to a scratch folder, read back and deleted; the post carries its bytes.
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ClubPacket-\(packageID)", directoryHint: .isDirectory)
        let destination = directory.appending(path: "\(SharedMarginExport.fileName(item.title))-\(packageID.suffix(8)).spokenmargins")
        let data: Data
        let manifest: SpokenMarginsPackageManifest
        do {
            manifest = try await SharePacketBuilder.writeArchive(
                package, packageID: packageID, directory: directory, destination: destination).manifest
            data = try await Self.offMain { try Data(contentsOf: destination) }
        } catch {
            await Self.removeOffMain(directory)
            throw error
        }
        await Self.removeOffMain(directory)
        // The identity a friend's copy keys the layer on, and what `recordExport` writes into `sharedAs`.
        guard let digest = manifest.contentDigest else { throw ClubPacketError.noDigest }
        // Sealing adds a fixed header, nonce and tag; over the server's limit the whole packet is refused, never cut.
        guard data.count + ClubSealing.overheadByteCount <= ClubClient.maximumPostBytes else {
            throw ClubClient.Failure.tooLarge
        }
        var seen = Set<String>()
        let sentIds = shareable.map(\.interjection.id).filter { seen.insert($0).inserted }
        ClubPacketExports.shared.hold(
            ClubPacketExports.Entry(itemId: item.id, manifest: manifest, selections: built.selections, revisions: built.revisions),
            digest: digest)
        return ClubOutgoingPacket(itemId: itemId, packageDigest: digest, marginIds: sentIds, packet: data)
    }

    /// The server took `packet`: its Margins' share revisions are saved and `sharedAs` recorded as Share records them
    /// (`SpokenMarginsPackageExportRecord.recordExport`), so `OwnMarginEchoes` knows them and replies link back. In one
    /// background step each; a packet this run didn't build does nothing.
    func recordClubPostShared(_ packet: ClubOutgoingPacket) {
        guard let entry = ClubPacketExports.shared.take(digest: packet.packageDigest),
              let store = try? requireStore() else { return }
        let revisions = entry.revisions
        let manifest = entry.manifest
        let selections = entry.selections
        let itemId = entry.itemId
        Task {
            try? await StoreReader(store).read { store in
                try store.withSessionTransaction {
                    for revision in revisions { try store.saveInterjectionShareRevision(revision) }
                }
            }
            try? await StoreReader(store).read {
                try SpokenMarginsPackageExportRecord.recordExport(manifest: manifest, selections: selections, repository: $0)
            }
            refreshMarginRowsInBackground(forItem: itemId)
        }
    }

    /// Share's placement note for the first of the item's own Margins that has one ("Getting the exact moment ready for
    /// this Margin.", or "Your friend's copy will find this Margin by its words…"), or nil. Share shows the note and
    /// does not hold the send for it; the only wait Share has is a voice being made, which a club post (each Margin's
    /// own recording) never starts.
    func clubPostReadiness(itemId: String, marginIds: [String]? = nil) -> String? {
        let wanted = marginIds.map(Set.init)
        let isNativeAudio = selectedItem.id == itemId
            ? selectedItem.isNativeAudio
            : libraryItems.first { $0.id == itemId }?.hasNativeAudio ?? false
        for row in marginRows where row.interjection.itemId == itemId && (wanted?.contains(row.interjection.id) ?? true) {
            let margin = ShareReviewSteps.Margin(
                row.interjection, isNativeAudio: isNativeAudio, playingThisItem: false, hasVoice: !row.isWritten)
            if let note = ShareReviewSteps.cardNote(margin) { return note }
        }
        return nil
    }
}

/// What one club packet reads from the store in one go.
private struct ClubPacketRead: Sendable {
    let source: SharedPacketSource
    let margins: [Interjection]
    let lastSentReadAloud: [String: Bool]
    let lastSentLeadIns: [String: Int]
}

enum ClubPacketError: Error {
    /// None of the named Margins can go in a packet (gone, no place, or neither words nor voice).
    case nothingToPost
    /// The written archive has no content digest.
    case noDigest
}

/// The packets built for a post, by digest, until the server takes them (`recordClubPostShared`) or the app quits. A
/// packet the server refused stays until the next post; each is a few small records.
@MainActor
final class ClubPacketExports {
    struct Entry {
        let itemId: String
        let manifest: SpokenMarginsPackageManifest
        let selections: [ReviewedInterjectionSelection]
        let revisions: [InterjectionShareRevision]
    }

    static let shared = ClubPacketExports()
    private var entries: [String: Entry] = [:]
    /// Packets kept at most; the oldest go first.
    private static let limit = 32
    private var order: [String] = []

    func hold(_ entry: Entry, digest: String) {
        if entries.updateValue(entry, forKey: digest) == nil { order.append(digest) }
        while order.count > Self.limit { entries[order.removeFirst()] = nil }
    }

    func take(digest: String) -> Entry? {
        order.removeAll { $0 == digest }
        return entries.removeValue(forKey: digest)
    }
}
