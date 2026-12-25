import Foundation
import SessionKit
import SessionKitAudio
import SessionKitFeeds
import SessionKitPersistence
import SessionKitSharing

/// `.spokenmargins` packets: reading, placing and writing them, and the friends' Margins they leave behind.
/// The steps follow the iPhone's `SpokenMarginsPackageImportCoordinator` and `Gate1AppModel+ShareExport`.
enum PacketHandlers {
    struct Read: Decodable { let path: String; let extractTo: String }
    struct Packet: Encodable {
        let manifest: SpokenMarginsPackageManifest
        let layers: [SharedCommentaryLayerArtifact]
        /// Each packed file's path in the packet, and where it was extracted.
        let assets: [String: String]
    }

    struct Accept: Decodable { let path: String; let itemId: String?; let shareLinkId: String? }
    struct MapAccept: Decodable { let path: String; let itemId: String? }
    struct MapAdded: Encodable { let itemId: String; let message: String }
    struct LayerID: Decodable { let layerId: String }
    struct SenderIDInput: Decodable { let senderId: String }
    struct ItemID: Decodable { let itemId: String }

    struct Preview: Encodable {
        let path: String
        let senderName: String?
        let itemTitle: String
        let showTitle: String?
        let marginCount: Int
        let spokenCount: Int
        let matchingItemId: String?
        let playableURL: String?
        let canonicalURL: String?
        /// What accepting needs: "nothing", "embedded", "podcast", "article", "ownCopy" or "map".
        let needs: String
        /// Set when this packet is already in the Library.
        let alreadyInItemId: String?
        let chapterCount: Int
        /// Adding a shared map would replace one the listener has.
        let replacesMap: Bool
        let margins: [PreviewMargin]
    }
    struct PreviewMargin: Encodable { let text: String; let audioPath: String?; let durationMs: Int?; let mediaTimeMs: Int?; let quote: String? }

    struct Layer: Encodable {
        let id: String, itemId: String, itemTitle: String
        let senderName: String?
        let receivedAt: Date
        let marginCount: Int, unheardCount: Int, ownCopies: Int
        let reportURL: String?
        let canHide: Bool
        /// A sentence when the Library's copy may not be the one the Margins were made on.
        let problem: String?
    }
    struct LayerMargin: Encodable {
        let id: String, text: String
        let audioPath: String?
        let durationMs: Int?, mediaTimeMs: Int?, charStart: Int?, charEnd: Int?
        let quote: String?
        /// Where it plays, in the words the iPhone uses.
        let placement: String
        let heard: Bool
    }
    struct Hidden: Encodable { let senderId: String; let name: String }

    struct Shareable: Encodable {
        let id: String, text: String
        let audioPath: String?
        let mediaTimeMs: Int?, charStart: Int?
        let quote: String?
        let included: Bool
    }
    /// `sendPath` is a smaller copy of the voice to send in place of the recording.
    struct Choice: Decodable { let id: String; let text: String?; let sendVoice: Bool; let durationMs: Int?; let sendPath: String? }
    /// `record` is false for a backup, which marks no Margin as shared. `isBackup` keeps the time each was made.
    struct Export: Decodable { let itemId: String; let margins: [Choice]; let senderName: String?; let includeText: Bool; let record: Bool; var isBackup: Bool? }
    struct Outcome: Decodable { let kind: String; let itemId: String?; let count: Int?; let title: String?; let reason: String? }
    struct Outcomes: Decodable { let outcomes: [Outcome] }
    struct Exported: Encodable { let path: String; let marginCount: Int; let omission: String?; let includesText: Bool }
    struct ShareInfo: Encodable { let itemTitle: String; let margins: [Shareable]; let canIncludeText: Bool }
    struct Restore: Decodable { let path: String; let extractTo: String }
    struct Restored: Encodable { let path: String; let name: String }
    struct BackedUpItem: Encodable { let id: String; let title: String }
    /// What a backup covers, and the Margins it can't: those with no place, and those on deleted items.
    struct Backable: Encodable { let items: [BackedUpItem]; let noPlace: Int; let deleted: Int }

    static let table: [String: CoreHandler] = [
        "packets.read": method { (input: Read) in
            let destination = URL(fileURLWithPath: input.extractTo)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let packet = try SpokenMarginsPackageArchive.read(from: URL(fileURLWithPath: input.path), extractingAssetsTo: destination)
            return Packet(manifest: packet.manifest, layers: packet.commentaryLayers,
                          assets: packet.extractedAssetURLs.mapValues(\.path))
        },
        "sharing.preview": method { (input: Read) in try preview(input) },
        "sharing.accept": method { (input: Accept) in try await accept(input) },
        "sharing.acceptMap": method { (input: MapAccept) in try acceptMap(input) },
        "sharing.layers": method { (_: Nothing) in try layers() },
        "sharing.margins": method { (input: LayerID) in try margins(layerId: input.layerId) },
        "sharing.remove": method { (input: LayerID) in
            let store = try CoreContext.current().store
            try ImportedLayerChange.apply(toLayerWithId: input.layerId, on: store) { $0.deletedAt = Date() }
            return Nothing()
        },
        "sharing.hide": method { (input: LayerID) in
            let context = try CoreContext.current()
            guard let layer = try context.store.loadImportedCommentaryLayer(id: input.layerId) else { return Nothing() }
            var keeper = hiddenSenders(context)
            guard keeper.hide(layer.senderId, displayLabel: layer.displayLabel) else {
                throw CoreFailure("cannot_hide", "This file doesn't say who sent it, so the sender can't be hidden. You can remove these Margins instead.")
            }
            return Nothing()
        },
        "sharing.hidden": method { (_: Nothing) in
            hiddenSenders(try CoreContext.current()).current.listed.map {
                Hidden(senderId: $0.senderId, name: FriendArrivalWords.hiddenSenderName($0.displayLabel))
            }
        },
        "sharing.unhide": method { (input: SenderIDInput) in
            var keeper = hiddenSenders(try CoreContext.current())
            keeper.unhide(input.senderId)
            return Nothing()
        },
        "sharing.shareable": method { (input: ItemID) in try shareInfo(itemId: input.itemId) },
        "sharing.export": method { (input: Export) in try export(input) },
        "sharing.restoreSummary": method { (input: Outcomes) in
            MarginsBackupImportSummary.text(for: input.outcomes.map { outcome in
                switch outcome.kind {
                case "added": .added(itemId: outcome.itemId ?? "", newMarginCount: outcome.count ?? 0)
                case "alreadyIn": .alreadyIn(itemId: outcome.itemId ?? "")
                default: .failed(title: outcome.title ?? "", reason: outcome.reason ?? "")
                }
            })
        },
        "sharing.itemsWithMargins": method { (_: Nothing) in try backable() },
        "sharing.backupPackets": method { (input: Restore) in
            let folder = URL(fileURLWithPath: input.extractTo)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            do {
                return try MarginsBackupArchive.extractPackets(from: URL(fileURLWithPath: input.path), into: folder)
                    .map { Restored(path: $0.url.path, name: $0.name) }
            } catch {
                throw CoreFailure("backup", MarginsBackupArchive.listenerMessage(for: error))
            }
        },
    ]

    // MARK: Reading

    static func readPacket(_ path: String, into folder: URL) throws -> VerifiedSpokenMarginsPackage {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return try SpokenMarginsPackageArchive.read(from: URL(fileURLWithPath: path), extractingAssetsTo: folder)
        } catch let error as SpokenMarginsPackageArchiveError {
            throw failure(PacketOpenFailureSheetContent(error.listenerOutcome))
        }
    }

    static func failure(_ words: PacketOpenFailureSheetContent) -> CoreFailure {
        CoreFailure("\(words.row)", "\(words.headline) \(words.line)")
    }

    private static func preview(_ input: Read) throws -> Preview {
        let store = try CoreContext.current().store
        let contents = try readPacket(input.path, into: URL(fileURLWithPath: input.extractTo))
        let manifest = contents.manifest
        let item = manifest.item
        let isMap = ListeningMapPacket.isMapPacket(manifest)
        let proposal = ListeningMapPacket.proposal(in: contents)
        let matching = try proposal.map { try mapItemId(for: contents, proposal: $0, store: store) }
            ?? matchingItemId(for: contents, store: store)
        let replacesMap = try proposal.flatMap { proposal in
            try matching.map { try SharedTextListeningMapImporter.existing(for: proposal, itemId: $0, repository: store) == .differentMap }
        } ?? false
        let needs: String
        if isMap {
            needs = "map"
        } else {
            switch PackageImportPolicy.itemSource(
                matchingItemId: matching, transportKind: manifest.itemTransport.kind, itemType: item.itemType) {
            case .existing: needs = "nothing"
            case .embeddedText: needs = "embedded"
            case .acquirePodcast where SharedPodcastResolutionPolicy.hasReference(item): needs = "podcast"
            case .acquireArticle where item.canonicalURL != nil && item.itemType == .text: needs = "article"
            default: needs = "ownCopy"
            }
        }
        let records = contents.commentaryLayers.first?.interjections ?? []
        let previews = records.map { record -> PreviewMargin in
            let representation = record.defaultRepresentation
            let asset = representation?.assetId.flatMap { id in manifest.assets.first { $0.id == id } }
            return PreviewMargin(
                text: representation?.approvedTranscript ?? "",
                audioPath: asset.flatMap { contents.extractedAssetURLs[$0.id]?.path },
                durationMs: asset?.durationMs, mediaTimeMs: record.anchor.mediaTimeMs, quote: record.anchor.exactText)
        }
        let already = try alreadyImported(contents, store: store)
        return Preview(
            path: input.path, senderName: SharedPacketArrival.senderName(manifest.senderDisplayLabel), itemTitle: item.title,
            showTitle: item.showTitle, marginCount: previews.count, spokenCount: previews.filter { $0.audioPath != nil }.count,
            matchingItemId: matching, playableURL: item.enclosureURL, canonicalURL: item.canonicalURL, needs: needs,
            alreadyInItemId: already, chapterCount: proposal?.scenes.count ?? 0, replacesMap: replacesMap, margins: previews)
    }

    static func alreadyImported(_ contents: VerifiedSpokenMarginsPackage, store: SQLiteSessionStore) throws -> String? {
        guard let digest = contents.manifest.contentDigest else { return nil }
        let check = PackageImportPolicy.duplicateCheck(
            existing: try store.loadImportedCommentaryLayer(packageDigest: digest),
            loadItem: { try? store.loadItem(id: $0) },
            hasValidItemAssociation: { layer, item in
                SharedPacketItemMatcher.layerHasValidItemAssociation(
                    layer, item: item, ownedAudiobookDigest: ownedDigest(item, store: store))
            })
        guard case .alreadyImported(let itemId) = check,
              try store.loadImportedCommentaryLayer(packageDigest: digest)?.deletedAt == nil else { return nil }
        return itemId
    }

    private static func ownedDigest(_ item: Item, store: SQLiteSessionStore) -> String? {
        item.mediaType == "audiobook"
            ? SharedPacketItemMatcher.ownedAudiobookDigest(for: item, assets: (try? store.loadOwnedOfflineAssets(itemId: item.id)) ?? [])
            : nil
    }

    /// Replies go to the item holding the Margins they answer; otherwise the one item that is this work.
    static func matchingItemId(for contents: VerifiedSpokenMarginsPackage, store: SQLiteSessionStore) throws -> String? {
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

    // MARK: Shared Listening Maps

    /// A map's item is found by its identity, then, for a PDF or EPUB the listener chose, by where its chapters land.
    private static func mapItemId(
        for contents: VerifiedSpokenMarginsPackage, proposal: PortableListeningMapProposalArtifact, store: SQLiteSessionStore
    ) throws -> String? {
        let match = ListeningMapPacketItemMatcher.match(
            packetItem: contents.manifest.item, proposal: proposal, among: try store.listItems())
        if case .item(let id) = match { return id }
        return nil
    }

    private static func acceptMap(_ input: MapAccept) throws -> MapAdded {
        let context = try CoreContext.current()
        let store = context.store
        let folder = context.cache.appendingPathComponent("shared-map-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let contents = try readPacket(input.path, into: folder)
        guard let proposal = ListeningMapPacket.proposal(in: contents) else {
            throw CoreFailure("fileDamaged", "This file doesn't carry a Listening Map.")
        }
        guard let itemId = try input.itemId ?? mapItemId(for: contents, proposal: proposal, store: store) else {
            throw CoreFailure("needs_item", "Add your copy to the Library, then choose it here.")
        }
        do {
            let outcome = try SharedTextListeningMapImporter.importMap(
                contents, into: try store.loadItem(id: itemId),
                senderLabel: SharedPacketArrival.senderName(contents.manifest.senderDisplayLabel), repository: store)
            return MapAdded(itemId: itemId, message: outcome.message)
        } catch SessionKitError.persistenceFailed(let reason) where reason == "shared_map_not_found_in_item" {
            throw CoreFailure("needs_item", "This Listening Map's chapters weren't found in that item. Choose the copy it was made on.")
        }
    }

    // MARK: Placing by transcript

    /// Moves a friend's podcast Margins to where their words are said in the listener's copy, once it has a
    /// transcript. The iPhone's rules (`ImportedPodcastPlacement`) without acoustic matching, which needs ShazamKit.
    private static func placeByTranscript(itemId: String, store: SQLiteSessionStore) throws {
        guard let transcript = try store.loadTranscriptTimeline(itemId: itemId) else { return }
        let layers = try store.loadImportedCommentaryLayers(itemId: itemId).filter { $0.deletedAt == nil }
        let work = ImportedPodcastPlacement.podcastLayerRecords(layers: layers) {
            try? store.loadImportedCommentaryInterjections(layerId: $0.id)
        }
        // Stands in for the audio file's digest: placements are redone only for a different transcript.
        let edition = "transcript:\(transcript.id)"
        for (stored, records) in work where stored.resolvedRecipientEditionSHA256 != edition {
            var layer = stored
            let queries = records.map {
                PodcastPortableAnchorQuery(
                    packageScopedId: $0.packageScopedId, senderMediaTimeMs: $0.anchorEvidence.mediaTimeMs, evidence: [],
                    evidenceWasDeclared: !$0.anchorEvidence.machineEvidenceAssetIds.isEmpty)
            }
            let placements = ImportedPodcastPlacement.fuse(
                queries: queries, records: records, acoustic: [:], recipientTranscript: transcript.timeline)
            let updated = ImportedPodcastPlacement.apply(
                placements, to: records, layer: &layer, recipientDigest: edition,
                recipientDurationMs: try store.loadItem(id: itemId).media?.durationMs)
            try store.saveImportedCommentaryLayer(layer)
            for margin in updated { try store.saveImportedCommentaryInterjection(margin) }
        }
    }

    // MARK: Accepting

    static func accept(_ input: Accept) async throws -> Layer {
        let context = try CoreContext.current()
        let store = context.store
        let incoming = context.files.appendingPathComponent("SpokenMargins/IncomingPackages")
        let root = incoming.appendingPathComponent(UUID().uuidString)
        // The extracted voices are played from here for as long as a layer or Margin names them.
        defer { _ = FriendPacketFolders.removeIfUnused(folder: root.lastPathComponent, directory: incoming, keeping: [], store: store) }
        let contents = try readPacket(input.path, into: root.appendingPathComponent("assets"))
        let manifest = contents.manifest
        guard !ListeningMapPacket.isMapPacket(manifest) else {
            throw CoreFailure("map_packet", "This file carries a Listening Map and no Margins.")
        }
        guard let digest = manifest.contentDigest else { throw CoreFailure("fileDamaged", "This file couldn't be opened.") }
        if let link = input.shareLinkId {
            _ = try? ImportedMarginResends.rememberShareLink(link, onLayerWithDigest: digest, repository: store)
        }
        if let itemId = try alreadyImported(contents, store: store),
           let layer = try store.loadImportedCommentaryLayer(packageDigest: digest) {
            return try describe(layer, store: store, itemId: itemId)
        }
        let (item, local) = try await destination(for: contents, chosen: input.itemId, store: store)
        let itemId = item.id
        if let existing = try store.loadImportedCommentaryLayer(packageDigest: digest) {
            // Removed, or left on a wrong or deleted item: the same file brings it back onto this one.
            try SpokenMarginsPackageImporter.repairAssociation(
                existing: existing, contents: contents, itemId: itemId, localItem: local, itemText: item.text, repository: store)
            try ImportedLayerChange.apply(toLayerWithId: existing.id, on: store) { $0.deletedAt = nil }
        } else {
            _ = try SpokenMarginsPackageImporter.importPackage(
                contents, itemId: itemId, localItem: local, itemText: item.text, shareLinkId: input.shareLinkId,
                repository: store, mergeScope: ClubImportPlacement.directScope(clubs: (try? store.loadClubs()) ?? []))
        }
        try placeByTranscript(itemId: itemId, store: store)
        // A sender who shares again adds to their earlier layer, so the layer may not carry this digest.
        let layer = try store.loadImportedCommentaryLayer(packageDigest: digest)
            ?? store.loadImportedCommentaryLayers(itemId: itemId).filter { $0.deletedAt == nil }.max { $0.importedAt < $1.importedAt }
        guard let layer else { throw CoreFailure("import_failed", "These Margins couldn't be added. Nothing was changed.") }
        return try describe(layer, store: store, itemId: itemId)
    }

    /// The Library item a packet's Margins go on, added when the packet carries or names enough to add it.
    static func destination(
        for contents: VerifiedSpokenMarginsPackage, chosen: String?, store: SQLiteSessionStore
    ) async throws -> (item: Item, local: SharedItemIdentity) {
        let manifest = contents.manifest
        let itemId: String
        if let chosen {
            itemId = chosen
        } else {
            switch PackageImportPolicy.itemSource(
                matchingItemId: try matchingItemId(for: contents, store: store),
                transportKind: manifest.itemTransport.kind, itemType: manifest.item.itemType) {
            case .existing(let id): itemId = id
            case .embeddedText: itemId = try installEmbeddedItem(contents, store: store)
            case .acquirePodcast: itemId = try await installPodcast(manifest.item, store: store)
            case .acquireArticle: throw CoreFailure("needs_item", "Add the same source to your Library first.")
            }
        }
        let item = try store.loadItem(id: itemId)
        let local = SharedPacketItemMatcher.localIdentity(for: item, ownedAudiobookDigest: ownedDigest(item, store: store))
        // The rule the preview's match and the import use, so Accept takes the item the preview offered (#6969 audit).
        guard ImportedItemResolver.mayHold(manifest.item, on: local) else {
            throw failure(PacketOpenFailureSheetContent(row: .fileDoesNotMatchLibrary))
        }
        return (item, local)
    }

    private static func installEmbeddedItem(_ contents: VerifiedSpokenMarginsPackage, store: SQLiteSessionStore) throws -> String {
        guard let artifactID = contents.manifest.itemTransport.embeddedArtifactId,
              let embedded = contents.embeddedTextItems.first(where: { $0.id == artifactID }),
              let digest = contents.manifest.contentDigest else {
            throw CoreFailure("fileDamaged", "This file couldn't be opened.")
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

    /// Looks the episode up as a shared link, and falls back to the file the packet names.
    private static func installPodcast(_ item: SharedItemIdentity, store: SQLiteSessionStore) async throws -> String {
        guard let url = item.canonicalURL, SharedPodcastResolutionPolicy.hasReference(item) else {
            throw CoreFailure("needs_item", "Add the same episode to your Library first.")
        }
        let request = LinkResolutionRequest(
            id: "shared-package-\(UUID().uuidString)", inputURL: url, sourceSurface: "spoken_margins_package",
            createdAt: Date(), preferredEnclosureURL: item.enclosureURL)
        var result: LinkResolutionResult
        do {
            result = try await PublicPodcastLinkResolver().resolveAsync(request)
        } catch {
            guard let fallback = SharedPodcastResolutionPolicy.packageReferenceResolution(item: item, request: request) else { throw error }
            result = fallback
        }
        // A page that has no audio any more leaves nothing to confuse the packet's own file with.
        if result.foundNoAudio, let fallback = SharedPodcastResolutionPolicy.packageReferenceResolution(item: item, request: request) {
            result = fallback
        }
        result = try SharedPodcastResolutionPolicy.settle(result, item: item, request: request).result
        let profile = RuntimeCapabilityProfile(id: "android", displayName: "Android", capabilities: ["sync": ["canonical_persistence"]])
        let engine = SessionEngine(profile: profile, repository: store)
        guard let saved = try engine.importResolvedSourceLinkInBackground(request, result: result, listenerAdded: false) else {
            throw CoreFailure("needs_item", "That episode couldn't be found. Add it to your Library, then open these Margins again.")
        }
        return saved.id
    }

    // MARK: Friends

    static func hiddenSenders(_ context: CoreContext) -> HiddenSendersKeeper {
        HiddenSendersKeeper(directory: context.files.appendingPathComponent("SpokenMargins/Senders"))
    }

    private static func layers() throws -> [Layer] {
        let context = try CoreContext.current()
        // A club's Margins show on the club, as on iPhone.
        let clubOwned = ((try? context.store.loadClubs()) ?? []).reduce(into: Set<String>()) { $0.formUnion($1.ownedLayerIds) }
        let all = try context.store.loadImportedCommentaryLayers()
            .filter { $0.deletedAt == nil && $0.itemId != nil && !clubOwned.contains($0.id) }
        return try hiddenSenders(context).current.visible(all)
            .filter { (try? context.store.loadItem(id: $0.itemId!))?.deletedAt == nil && (try? context.store.loadItem(id: $0.itemId!)) != nil }
            .sorted { $0.importedAt > $1.importedAt }
            .map { try describe($0, store: context.store, itemId: $0.itemId!) }
    }

    /// What the listener's own Margins were sent as, so their echoes in a friend's file aren't shown as the friend's.
    private static func ownIdentities(itemId: String?, store: SQLiteSessionStore) throws -> Set<MarginPacketIdentity> {
        guard let itemId else { return [] }
        return OwnMarginEchoes.identities(of: try store.loadInterjections(itemId: itemId).filter { $0.status != "deleted" })
    }

    private static func describe(_ layer: ImportedCommentaryLayer, store: SQLiteSessionStore, itemId: String) throws -> Layer {
        let item = try store.loadItem(id: itemId)
        let saved = try store.loadImportedCommentaryInterjections(layerId: layer.id)
        let own = try ownIdentities(itemId: itemId, store: store)
        let friends = saved.filter { !OwnMarginEchoes.isEcho($0, in: layer, ownIdentities: own) }
        return Layer(
            id: layer.id, itemId: itemId, itemTitle: item.title, senderName: SharedPacketArrival.senderName(layer.displayLabel),
            receivedAt: layer.importedAt, marginCount: friends.count, unheardCount: friends.filter(\.isNewToListener).count,
            ownCopies: saved.count - friends.count,
            reportURL: layer.shareLinkId.flatMap(ShareLinkReport.pageURL(forLinkId:))?.absoluteString,
            canHide: SenderID.valid(layer.senderId) != nil,
            problem: FriendArrivalWords.placementProblem(layer.sourceResolutionStatus))
    }

    private static func margins(layerId: String) throws -> [LayerMargin] {
        let context = try CoreContext.current()
        // The transcript may have arrived since the Margins did.
        if let itemId = try context.store.loadImportedCommentaryLayer(id: layerId)?.itemId {
            try placeByTranscript(itemId: itemId, store: context.store)
        }
        guard let layer = try context.store.loadImportedCommentaryLayer(id: layerId) else { return [] }
        let item = try layer.itemId.map { try context.store.loadItem(id: $0) }
        let saved = try context.store.loadImportedCommentaryInterjections(layerId: layerId)
        let friends = OwnMarginEchoes.withoutEchoes(
            saved, in: layer, ownIdentities: try ownIdentities(itemId: layer.itemId, store: context.store))
        return hiddenSenders(context).current.visible(friends)
            .map { margin in
                LayerMargin(
                    id: "shared::\(layer.id)::\(margin.id)", text: margin.approvedTranscript, audioPath: margin.audioPath, durationMs: margin.audioDurationMs,
                    mediaTimeMs: margin.resolution.localMediaTimeMs ?? margin.anchorEvidence.mediaTimeMs,
                    charStart: margin.resolution.localStartChar, charEnd: margin.resolution.localEndChar,
                    quote: margin.anchorEvidence.exactText,
                    placement: SharedMarginPlacementWording.line(for: margin, in: layer, durationMs: item?.media?.durationMs)
                        ?? SharedMarginPlacementWording.importSheetLine(for: margin.resolution),
                    heard: !margin.isNewToListener)
            }
            .sorted { ($0.charStart ?? $0.mediaTimeMs ?? .max) < ($1.charStart ?? $1.mediaTimeMs ?? .max) }
    }

    // MARK: Sending

    /// The listener's finished Margins, placed or not, as the iPhone's share sheet lists them. A mark nobody has
    /// answered holds no words and is never sent.
    private static func markedMargins(itemId: String, store: SQLiteSessionStore) throws -> [Interjection] {
        try store.loadInterjections(itemId: itemId).filter { $0.status == "active" && $0.targetType == .item }
    }

    private static func backable() throws -> Backable {
        let store = try CoreContext.current().store
        var items: [BackedUpItem] = []
        var noPlace = 0, deleted = 0
        for item in try store.listItemSummaries(includeDeleted: true) {
            let margins = try markedMargins(itemId: item.id, store: store)
            guard item.deletedAt == nil else {
                deleted += margins.count
                continue
            }
            let placed = ShareableMargins.filter(margins).count
            noPlace += margins.count - placed
            if placed > 0 { items.append(BackedUpItem(id: item.id, title: item.title)) }
        }
        return Backable(items: items, noPlace: noPlace, deleted: deleted)
    }

    /// Text travels only inside a file for a source with no link. Never a podcast's (a private feed's episode has no
    /// sendable link either) or a meeting's.
    private static func canEmbedText(_ item: Item, identity: SharedItemIdentity) -> Bool {
        identity.canonicalURL == nil && SharedItemIdentityBuilder.itemType(for: item) != .podcast
            && SharedItemTransportRule.allowsEmbeddedText(item)
            && !(item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func ownMargins(itemId: String, store: SQLiteSessionStore) throws -> [Interjection] {
        ShareableMargins.filter(try markedMargins(itemId: itemId, store: store))
            .sorted { ($0.anchor.mediaTimeMs ?? $0.anchor.startChar, $0.createdAt) < ($1.anchor.mediaTimeMs ?? $1.anchor.startChar, $1.createdAt) }
    }

    /// Own voices are stored relative to the files folder, as on iPhone ("SpokenMargins/interjections/..." or the
    /// older "interjections/..."); an absolute path is used as it is.
    private static func voicePath(_ margin: Interjection, _ context: CoreContext) -> String? {
        guard let stored = margin.audioPath, !stored.isEmpty else { return nil }
        let path = MarginHandlers.resolve(stored, files: context.files).path
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    private static func shareInfo(itemId: String) throws -> ShareInfo {
        let context = try CoreContext.current()
        let store = context.store
        let item = try store.loadItem(id: itemId)
        let margins = try ownMargins(itemId: itemId, store: store)
        let starting = Set(SharedMarginTextRequirement.initiallyIncluded(margins).map(\.sessionScopedId))
        let identity = SharedItemIdentityBuilder.exportIdentity(for: item, draftEditionDigests: [], localAudioDigest: nil)
        return ShareInfo(
            itemTitle: item.title,
            margins: margins.map { margin in
                Shareable(
                    id: margin.sessionScopedId, text: SharedMarginTextRequirement.initialReviewedText(for: margin),
                    // Where the recording should be, even when it's gone, so the screen can say so.
                    audioPath: margin.audioPath.flatMap { $0.isEmpty ? nil : MarginHandlers.resolve($0, files: context.files).path },
                    mediaTimeMs: margin.anchor.mediaTimeMs, charStart: item.media == nil ? margin.anchor.startChar : nil,
                    quote: margin.anchor.anchorBefore, included: starting.contains(margin.sessionScopedId))
            },
            canIncludeText: canEmbedText(item, identity: identity))
    }

    private static func export(_ input: Export) throws -> Exported {
        let written = try write(input)
        if input.record { try written.record() }
        return written.exported
    }

    /// Writes the packet and marks nothing. `record` remembers each Margin as shared, for once it has really gone:
    /// a link calls it only after the server took the packet.
    static func write(_ input: Export) throws -> (exported: Exported, record: () throws -> Void) {
        let context = try CoreContext.current()
        let store = context.store
        let source = try store.sharedPacketSource(itemId: input.itemId, includesFingerprintSpine: false)
        let item = source.item
        let byId = Dictionary(try ownMargins(itemId: input.itemId, store: store).map { ($0.sessionScopedId, $0) }, uniquingKeysWith: { a, _ in a })

        var chosen: [(margin: Interjection, choice: Choice, text: String)] = []
        for choice in input.margins {
            guard let margin = byId[choice.id] else { continue }
            var text = (choice.text ?? SharedMarginTextRequirement.initialReviewedText(for: margin))
            if !SharedMarginTextRequirement.hasReviewedText(text) {
                text = SharedMarginPlaceholder.words(for: margin, itemTitle: item.title, hasVoice: choice.sendVoice && voicePath(margin, context) != nil) ?? ""
            }
            chosen.append((margin, choice, text))
        }
        let (sendable, omission) = SharedMarginTextRequirement.shareable(chosen) { $0.text }
        guard !sendable.isEmpty else {
            throw CoreFailure("nothing_to_share", omission ?? "Select at least one Margin with reviewed text.")
        }

        var selections: [ReviewedInterjectionSelection] = []
        var revisions: [InterjectionShareRevision] = []
        let isRecording = item.media != nil && !SpokenNoteItem.isSpokenNote(mediaType: item.mediaType)
        let chapters = (try? store.loadTranscriptTimelineChapters(itemId: item.id)) ?? []
        for (index, entry) in sendable.enumerated() {
            let (margin, choice, text) = entry
            let revision = InterjectionShareRevision(
                id: "share-revision-\(UUID().uuidString.lowercased())", interjectionId: margin.id, itemId: margin.itemId,
                sessionId: margin.sessionId,
                // A backup keeps when each Margin was made, so a restored one keeps its place in the list.
                createdAt: input.isBackup == true ? margin.createdAt : Date(),
                approvedTranscript: text.trimmingCharacters(in: .whitespacesAndNewlines), cleanedAudioPath: nil,
                cleanedAudioDurationMs: nil, decisions: [], anchorBefore: margin.anchor.anchorBefore,
                anchorAfter: margin.anchor.anchorAfter, status: .senderApproved)
            revisions.append(revision)
            let representation: ReviewedRepresentationSelection
            if choice.sendVoice, margin.audioPath != nil {
                // A voice the listener chose that can't be found fails the packet rather than going without it.
                let smaller = choice.sendPath.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
                guard let recorded = voicePath(margin, context), let duration = choice.durationMs, duration > 0 else {
                    throw CoreFailure("voice_unavailable", "A Margin's recording couldn't be read, so nothing was made. Send it as words only, or leave it out.")
                }
                representation = .originalAudio(sourceURL: URL(fileURLWithPath: smaller ?? recorded), durationMs: duration)
            } else {
                representation = .textOnly
            }
            selections.append(ReviewedInterjectionSelection(
                packageScopedId: String(format: "margin-%04d", index + 1), revision: revision,
                anchor: SharedMarginExport.anchor(
                    for: margin, item: item, isNativeAudio: isRecording, mediaChapters: chapters, machineEvidenceAssetIds: []),
                representation: representation, replyTo: margin.replyTo))
        }

        let localDigest = ownedDigest(item, store: store)
        let identity = SharedItemIdentityBuilder.exportIdentity(
            for: item, draftEditionDigests: sendable.map(\.margin.sourceExactEditionSHA256), localAudioDigest: localDigest)
        let transport = SharedMarginExport.itemTransport(
            item: item, identity: identity, isAppAuthored: false, confirmsPrivateRights: input.includeText && canEmbedText(item, identity: identity))
        let packageID = "package-\(UUID().uuidString.lowercased())"
        let name = input.senderName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let package = try SpokenMarginsPackageBuilder.prepare(
            packageId: packageID, createdAt: Date(), item: identity, itemTransportSelection: transport, selections: selections,
            mapProposals: SharedMarginExport.mapProposals(
                source.mapProposals, currentProposalID: source.currentMapProposalId, for: item, mediaChapters: chapters),
            localSourceTexts: source.localSourceTexts, phraseSketches: source.phraseSketch.map { [$0] } ?? [],
            senderDisplayLabel: (name?.isEmpty ?? true) ? nil : name,
            senderID: SenderIdentityFileStore<SenderIDLedger>.ledger(in: context.files.appendingPathComponent("SpokenMargins/Senders")).phoneSenderID())
        let directory = context.files.appendingPathComponent("SpokenMargins/SharedPackages")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(
            "\(SharedMarginExport.fileName(item.title))-\(packageID.suffix(8)).spokenmargins")
        let manifest = try SpokenMarginsPackageArchive.write(package, to: destination)
        // Saved only once the file is written, then remembered on each Margin so replies can find their parent.
        let written = (revisions, selections)
        let record = {
            try store.withSessionTransaction {
                for revision in written.0 { try store.saveInterjectionShareRevision(revision) }
            }
            try? SpokenMarginsPackageExportRecord.recordExport(manifest: manifest, selections: written.1, repository: store)
        }
        let embedded: Bool = { if case .embeddedText = transport { return true }; return false }()
        return (Exported(path: destination.path, marginCount: sendable.count, omission: omission, includesText: embedded), record)
    }
}
