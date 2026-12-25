import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing

/// A club post's packets, out and in (#6948). The iPhone keeps these apart from Share and from opening a file
/// (`Gate1AppModel+ClubPost`, `stageClubPost`), and so does this: a post carries the club's own sender id, merges only
/// into the club's layers, fetches nothing and opens nothing.
enum ClubPosting {
    enum Failure: Error { case nothingToPost }

    struct Built {
        let outgoing: ClubOutgoingPacket
        let manifest: SpokenMarginsPackageManifest
        let selections: [ReviewedInterjectionSelection]
        let revisions: [InterjectionShareRevision]
    }

    private static func sendersDirectory() throws -> URL {
        try CoreContext.current().files.appendingPathComponent("SpokenMargins/Senders")
    }

    static func hiddenSenders() throws -> HiddenSendersKeeper {
        HiddenSendersKeeper(directory: try sendersDirectory())
    }

    /// Hide this Margin, or (with no Margin named) this sender, on this phone only.
    static func hide(layerId: String, marginId: String?) throws {
        let store = try CoreContext.current().store
        guard let layer = try store.loadImportedCommentaryLayer(id: layerId) else { return }
        var keeper = try hiddenSenders()
        if let marginId {
            guard let margin = try store.loadImportedCommentaryInterjections(layerId: layerId).first(where: { $0.id == marginId }) else { return }
            _ = keeper.hideMargin(margin.id, senderLabel: layer.displayLabel, text: margin.approvedTranscript)
        } else {
            _ = keeper.hide(layer.senderId, displayLabel: layer.displayLabel)
        }
    }

    /// One id per club on this phone, never the phone's share id.
    static func senderID(clubId: String) throws -> String? {
        SenderIdentityFileStore<SenderIDLedger>.ledger(in: try sendersDirectory()).clubSenderID(clubId: clubId)
    }

    static func voicePath(_ margin: Interjection) -> String? { voicePath(margin.audioPath) }

    static func voicePath(_ stored: String?) -> String? {
        stored.flatMap { stored in
            guard !stored.isEmpty, let path = try? MarginHandlers.resolve(stored).path else { return nil }
            return FileManager.default.fileExists(atPath: path) ? path : nil
        }
    }

    /// The item's own Margins that a packet could carry, in the order they sit in the source.
    static func ownMargins(itemId: String, store: SQLiteSessionStore) throws -> [Interjection] {
        ShareableMargins.filter(try store.loadInterjections(itemId: itemId).filter { $0.status != "deleted" })
            .sorted { ($0.anchor.mediaTimeMs ?? $0.anchor.startChar, $0.createdAt) < ($1.anchor.mediaTimeMs ?? $1.anchor.startChar, $1.createdAt) }
    }

    // MARK: Out

    static func build(
        itemId: String, marginIds: [String], clubId: String, senderName: String?, durations: [String: Int]
    ) throws -> Built {
        let store = try CoreContext.current().store
        let source = try store.sharedPacketSource(itemId: itemId, includesFingerprintSpine: false)
        let item = source.item
        let wanted = Set(marginIds)
        let picked = try ownMargins(itemId: itemId, store: store).filter { wanted.contains($0.id) }
        let written = picked.map { margin -> (margin: Interjection, text: String) in
            var text = SharedMarginTextRequirement.initialReviewedText(for: margin)
            if !SharedMarginTextRequirement.hasReviewedText(text) {
                text = SharedMarginPlaceholder.words(for: margin, itemTitle: item.title, hasVoice: voicePath(margin) != nil) ?? ""
            }
            return (margin, text)
        }
        let (sendable, _) = SharedMarginTextRequirement.shareable(written) { $0.text }
        guard !sendable.isEmpty else { throw Failure.nothingToPost }

        var selections: [ReviewedInterjectionSelection] = []
        var revisions: [InterjectionShareRevision] = []
        let chapters = try store.loadTranscriptTimelineChapters(itemId: item.id)
        let isRecording = item.media != nil && !SpokenNoteItem.isSpokenNote(mediaType: item.mediaType)
        for (index, entry) in sendable.enumerated() {
            let (margin, text) = entry
            let revision = InterjectionShareRevision(
                id: "share-revision-\(UUID().uuidString.lowercased())", interjectionId: margin.id, itemId: margin.itemId,
                sessionId: margin.sessionId, createdAt: Date(),
                approvedTranscript: text.trimmingCharacters(in: .whitespacesAndNewlines), cleanedAudioPath: nil,
                cleanedAudioDurationMs: nil, decisions: [], anchorBefore: margin.anchor.anchorBefore,
                anchorAfter: margin.anchor.anchorAfter, status: .senderApproved)
            revisions.append(revision)
            // A recording that is gone goes as words; one whose length can't be read fails the packet.
            let representation: ReviewedRepresentationSelection
            if let path = voicePath(margin) {
                guard let duration = durations[margin.id], duration > 0 else {
                    throw CoreFailure("voice_unavailable", "A Margin's recording couldn't be read.")
                }
                representation = .originalAudio(sourceURL: URL(fileURLWithPath: path), durationMs: duration)
            } else {
                representation = .textOnly
            }
            selections.append(ReviewedInterjectionSelection(
                packageScopedId: String(format: "margin-%04d", index + 1), revision: revision,
                anchor: SharedMarginExport.anchor(
                    for: margin, item: item, isNativeAudio: isRecording, mediaChapters: chapters, machineEvidenceAssetIds: []),
                representation: representation, replyTo: margin.replyTo))
        }

        let ownedDigest = item.mediaType == "audiobook"
            ? SharedPacketItemMatcher.ownedAudiobookDigest(for: item, assets: (try? store.loadOwnedOfflineAssets(itemId: item.id)) ?? [])
            : nil
        let identity = SharedItemIdentityBuilder.exportIdentity(
            for: item, draftEditionDigests: sendable.map(\.margin.sourceExactEditionSHA256), localAudioDigest: ownedDigest)
        let transport = SharedMarginExport.itemTransport(
            item: item, identity: identity, isAppAuthored: false, confirmsPrivateRights: false)
        let packageID = "package-\(UUID().uuidString.lowercased())"
        let name = senderName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let package = try SpokenMarginsPackageBuilder.prepare(
            packageId: packageID, createdAt: Date(), item: identity, itemTransportSelection: transport, selections: selections,
            mapProposals: SharedMarginExport.mapProposals(
                source.mapProposals, currentProposalID: source.currentMapProposalId, for: item, mediaChapters: chapters),
            localSourceTexts: source.localSourceTexts, phraseSketches: source.phraseSketch.map { [$0] } ?? [],
            senderDisplayLabel: (name?.isEmpty ?? true) ? nil : name,
            senderID: try senderID(clubId: clubId))

        // The post carries the archive's bytes; the scratch file is removed.
        let directory = try CoreContext.current().cache.appendingPathComponent("ClubPacket-\(packageID)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent(
            "\(SharedMarginExport.fileName(item.title))-\(packageID.suffix(8)).spokenmargins")
        let manifest = try SpokenMarginsPackageArchive.write(package, to: destination)
        let data = try Data(contentsOf: destination)
        guard let digest = manifest.contentDigest else { throw CoreFailure("no_digest", "These Margins couldn't be packed.") }
        // Sealing adds a fixed overhead; over the server's limit the whole packet is refused, never cut.
        guard data.count + ClubSealing.overheadByteCount <= ClubClient.maximumPostBytes else { throw ClubClient.Failure.tooLarge }
        return Built(
            outgoing: ClubOutgoingPacket(
                itemId: itemId, packageDigest: digest, marginIds: sendable.map(\.margin.id), packet: data),
            manifest: manifest, selections: selections, revisions: revisions)
    }

    /// The server took the packet: save its revisions and `sharedAs`, as Share does.
    static func recordShared(_ built: Built) throws {
        let store = try CoreContext.current().store
        try store.withSessionTransaction {
            for revision in built.revisions { try store.saveInterjectionShareRevision(revision) }
        }
        try? SpokenMarginsPackageExportRecord.recordExport(manifest: built.manifest, selections: built.selections, repository: store)
    }

    // MARK: The Post sheet

    struct SheetMargin: Encodable {
        let id: String
        let words: String?
        let preview: String
        let audioPath: String?
        let timeLabel: String?
        let ticked: Bool
    }
    struct SheetGroup: Encodable { let itemId: String; let title: String; let inClub: Bool; let margins: [SheetMargin] }
    struct Sheet: Encodable {
        let clubName: String
        let faces: [ClubViews.FaceView]
        let warning: String
        let groups: [SheetGroup]
    }

    static func sheet(clubId: String) throws -> Sheet {
        let store = try CoreContext.current().store
        guard let record = try store.loadClubs().first(where: { $0.clubId == clubId }) else {
            throw CoreFailure("not_in_club", "You're no longer in this club.")
        }
        let (own, margins) = try ClubViews.ownMargins(store: store)
        let offerable = ClubFeed.offerable(own, in: record)
        let tickedItems = ClubFeed.tickedItemIds(own, in: record)
        let titles = Dictionary(try store.listItemSummaries().map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let groups = Dictionary(grouping: offerable, by: \.itemId)
            .sorted { ($0.value.map(\.createdAt).max() ?? .distantPast) > ($1.value.map(\.createdAt).max() ?? .distantPast) }
            .map { itemId, group in
                SheetGroup(
                    itemId: itemId, title: titles[itemId] ?? "", inClub: record.itemIds.contains(itemId),
                    margins: group.compactMap { margins[$0.marginId] }
                        .sorted { ($0.anchor.mediaTimeMs ?? 0, $0.createdAt) < ($1.anchor.mediaTimeMs ?? 0, $1.createdAt) }
                        .map { margin in
                            let text = SharedMarginTextRequirement.initialReviewedText(for: margin)
                            let voice = voicePath(margin)
                            return SheetMargin(
                                id: margin.id, words: voice == nil ? text : nil,
                                preview: text.isEmpty ? "Voice Margin" : text, audioPath: voice,
                                timeLabel: margin.anchor.mediaTimeMs.map(ClubViews.clock), ticked: tickedItems.contains(itemId))
                        })
            }
        return Sheet(
            clubName: record.name,
            faces: ClubFeed.faces(of: record, hidden: try hiddenSenders().current).map(ClubViews.FaceView.init),
            warning: ClubWords.postWarning, groups: groups)
    }
}

/// Places one fetched post quietly: no review, no fetch of a publisher's page, nothing plays.
struct ClubImporter: ClubImporting {
    func importPost(_ post: ClubIncomingPost) async -> ClubImportOutcome {
        guard !Task.isCancelled, let context = try? CoreContext.current() else { return .notNow }
        let store = context.store
        let incoming = context.files.appendingPathComponent("SpokenMargins/IncomingPackages")
        let root = incoming.appendingPathComponent(UUID().uuidString)
        // The extracted voices stay for as long as a layer or Margin names them.
        defer { _ = FriendPacketFolders.removeIfUnused(folder: root.lastPathComponent, directory: incoming, keeping: [], store: store) }
        let contents: VerifiedSpokenMarginsPackage
        do {
            let assets = root.appendingPathComponent("assets")
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
            let file = root.appendingPathComponent("package.spokenmargins")
            try post.packet.write(to: file)
            contents = try SpokenMarginsPackageArchive.read(from: file, extractingAssetsTo: assets)
        } catch {
            return .dropped(.unreadable)
        }
        do {
            return try place(contents, record: post.record, store: store)
        } catch {
            return .dropped(.rejected)
        }
    }

    private func place(
        _ contents: VerifiedSpokenMarginsPackage, record: ClubRecord, store: SQLiteSessionStore
    ) throws -> ClubImportOutcome {
        let manifest = contents.manifest
        guard let digest = manifest.contentDigest else { return .dropped(.unreadable) }
        let senderId = SenderID.valid(contents.senderIdentities.first?.senderId)
        let senderLabel = manifest.senderDisplayLabel
        let earlier = try store.loadImportedCommentaryLayer(packageDigest: digest)
        let clubs = (try? store.loadClubs()) ?? []
        if let earlier, earlier.deletedAt == nil, let itemId = earlier.itemId {
            return .imported(ClubImported(
                layerId: ClubImportPlacement.claimedLayerId(.duplicate(existingLayerId: earlier.id), record: record, otherClubs: clubs),
                packageDigest: digest, itemId: itemId, senderId: senderId, senderLabel: senderLabel, newMarginCount: 0))
        }
        let matching = try matchingItemId(for: contents, store: store)
        if let senderId, senderId == (try ClubPosting.senderID(clubId: record.clubId)) {
            // The listener's own post, met again after Leave and joining again: theirs, never a friend's.
            return .imported(ClubImported(
                layerId: nil, packageDigest: digest, itemId: matching ?? "", senderId: senderId,
                senderLabel: senderLabel, newMarginCount: 0, isOwn: true))
        }
        guard !ListeningMapPacket.isMapPacket(manifest) else { return .dropped(.needsReview) }
        if manifest.itemTransport.kind == .recipientSupplied, matching == nil { return .waitingForItem }
        let itemId: String
        switch ClubImportPlacement.itemSource(
            matchingItemId: matching, transportKind: manifest.itemTransport.kind, itemType: manifest.item.itemType) {
        case .existing(let id): itemId = id
        case .embeddedText: itemId = try installEmbeddedItem(contents, store: store)
        case .waitForListenersCopy: return .waitingForItem
        }
        let item = try store.loadItem(id: itemId)
        let local = SharedPacketItemMatcher.localIdentity(for: item, ownedAudiobookDigest: ownedDigest(item, store: store))
        // The rule the match and the import use: an answer that names no work goes on the item holding what it answers.
        guard ImportedItemResolver.mayHold(manifest.item, on: local) else { return .dropped(.rejected) }
        if let earlier {
            // Removed, or left on a deleted item: the same post brings it back.
            try SpokenMarginsPackageImporter.repairAssociation(
                existing: earlier, contents: contents, itemId: itemId, localItem: local, itemText: item.text, repository: store)
            try ImportedLayerChange.apply(toLayerWithId: earlier.id, on: store) { $0.deletedAt = nil }
        }
        var committedLayerId = earlier?.id
        var addedIds: [String] = []
        if earlier == nil {
            switch try SpokenMarginsPackageImporter.importPackage(
                contents, itemId: itemId, localItem: local, itemText: item.text, repository: store,
                mergeScope: ClubImportPlacement.scope(for: record)) {
            case .imported(let layerId, let interjectionIds):
                committedLayerId = layerId
                addedIds = interjectionIds
            case .duplicate(let layerId):
                committedLayerId = layerId
            }
        }
        guard let committedLayerId, let layer = try store.loadImportedCommentaryLayer(id: committedLayerId) else {
            return .dropped(.rejected)
        }
        let newCount = SharedPacketArrival.newMarginCount(
            importedIds: addedIds, saved: try store.loadImportedCommentaryInterjections(layerId: layer.id), layer: layer,
            ownMargins: try store.loadInterjections(itemId: itemId).filter { $0.status != "deleted" })
        return .imported(ClubImported(
            layerId: ClubImportPlacement.claimedLayerId(
                committed: layer.id, layerDigest: layer.packageDigest, packetDigest: digest, record: record, otherClubs: clubs),
            packageDigest: digest, itemId: itemId, senderId: senderId, senderLabel: senderLabel, newMarginCount: newCount))
    }

    private func ownedDigest(_ item: Item, store: SQLiteSessionStore) -> String? {
        item.mediaType == "audiobook"
            ? SharedPacketItemMatcher.ownedAudiobookDigest(for: item, assets: (try? store.loadOwnedOfflineAssets(itemId: item.id)) ?? [])
            : nil
    }

    /// Replies go to the item holding the Margins they answer; otherwise the one item that is this work.
    private func matchingItemId(for contents: VerifiedSpokenMarginsPackage, store: SQLiteSessionStore) throws -> String? {
        let rows = try store.listItemsForMatching(
            format: PortableArticleAnchorResolver.itemTextDigestFormat,
            needsDigests: SharedItemIdentityBuilder.isMatchedByItsText,
            digests: PortableArticleAnchorResolver.itemTextDigests)
        let items = rows.map(\.item).filter { $0.deletedAt == nil }
        let digests = Dictionary(rows.compactMap { row in row.textDigests.map { (row.item.id, $0) } },
                                 uniquingKeysWith: { first, _ in first })
        let parents = ReplyParentItemMatch.parents(in: contents.conversations)
        if !parents.isEmpty, let replied = ReplyParentItemMatch.itemId(
            for: contents.manifest.item, holdingParents: try store.itemIdsHoldingOwnMargins(sharedAs: parents),
            among: items, ownedAudiobookDigest: { ownedDigest($0, store: store) }, textDigests: { digests[$0.id] }) {
            return replied
        }
        return SharedPacketItemMatcher.matchingItemId(
            for: contents.manifest.item, among: items,
            ownedAudiobookDigest: { ownedDigest($0, store: store) }, textDigests: { digests[$0.id] })
    }

    private func installEmbeddedItem(_ contents: VerifiedSpokenMarginsPackage, store: SQLiteSessionStore) throws -> String {
        guard let artifactID = contents.manifest.itemTransport.embeddedArtifactId,
              let embedded = contents.embeddedTextItems.first(where: { $0.id == artifactID }),
              let digest = contents.manifest.contentDigest else {
            throw CoreFailure("fileDamaged", "This post couldn't be opened.")
        }
        let id = "item-shared-\(digest.prefix(20))"
        if var existing = try? store.loadItem(id: id) {
            if existing.deletedAt != nil { existing.deletedAt = nil; try store.saveItem(existing) }
            return id
        }
        var item = Item(id: id, title: contents.manifest.item.title, mediaType: "text", text: embedded.text,
                        externalReference: "shared-package:\(contents.manifest.packageId)", status: "ready",
                        externalReferenceType: "spoken_margins_package")
        item.createdAt = Date()
        try store.seed(item: item)
        return id
    }
}
