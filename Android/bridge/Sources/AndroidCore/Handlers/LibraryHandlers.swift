import Foundation
import SessionKit
import SessionKitPersistence

/// Library rows, collections, search, item text, the trash and downloads. The rules are SessionKit's; this file only
/// reads the store, calls them and shapes the answers for Kotlin (`core/data/.../data/library`).
enum LibraryHandlers {
    struct Row: Encodable {
        var id: String, title: String, mediaType: String, status: String
        var statusLabel: String
        var author: String?, sourceTitle: String?, sourceURL: String?, createdAt: Date?, publishedAt: String?
        var mediaURL: String?, artworkURL: String?, durationMs: Int?, textCharacterCount: Int?
        var finished = false, progress: Double?, marginCount = 0
        var downloaded = false, downloadState: String?, downloadProgress: Double?, downloadPath: String?, downloadError: String?
        var friendMarginCount = 0, newFriendMarginCount = 0, friendLine: String?
        var addedAt: Date?, lastListenedAt: Date?, deletedAt: Date?
        var draftNumber: Int?, olderDraft = false, canMarkUnfinished = false, draftAsked = false
        var description: String?
    }

    struct AddText: Decodable { let title: String; let text: String }
    struct ID: Codable { let id: String }
    struct IDs: Decodable { let ids: [String] }
    struct ItemID: Decodable { let itemId: String }
    struct Query: Decodable {
        var query: String?, content: String?, listening: String?, offline: String?, shared: String?, sort: String?
    }
    struct Listing: Encodable {
        let items: [Row]
        let finishedHidden: Int
        let caughtUp: Bool
        let filterTitle: String
        let filtered: Bool
    }
    struct Finished: Decodable { let itemId: String; let finished: Bool }
    struct Collection: Codable { let id: String; let name: String; let itemIds: [String]; let assignmentItemId: String? }
    struct Assignment: Decodable { let id: String; let itemId: String? }
    struct SaveCollection: Decodable { let id: String?; let name: String; let itemIds: [String] }
    struct Block: Encodable {
        var start: Int, end: Int
        var kind = "Paragraph"
        var level = 0
        var imageURL: String?
        var startMs: Int?
    }
    struct Line: Encodable { let startMs: Int, endMs: Int; let text: String }
    struct Text: Encodable { let itemId: String; let text: String; let blocks: [Block] }
    struct Done: Encodable { let ok = true }
    struct Removed: Encodable { let ids: [String] }

    static let table: [String: CoreHandler] = [
        "library.list": method { (_: Nothing) in
            try rows(CoreContext.current()).map(\.row)
        },
        "library.query": method { (input: Query) in
            listing(try rows(CoreContext.current()), query: libraryQuery(input))
        },
        "library.row": method { (input: ID) in
            let context = try CoreContext.current()
            guard var row = try rows(context).first(where: { $0.row.id == input.id })?.row else { return Row?.none }
            row.description = try context.store.loadItem(id: input.id).descriptionText // not in the list's summaries
            return row
        },
        "library.item": method { (input: ID) in try CoreContext.current().store.loadItem(id: input.id) },
        "library.addText": method { (input: AddText) in
            let id = "item-\(UUID().uuidString.lowercased())"
            var item = Item(id: id, title: input.title, mediaType: "text", text: input.text, externalReference: nil, status: "ready")
            item.createdAt = Date()
            try CoreContext.current().store.saveItem(item)
            return ID(id: id)
        },
        "library.transcript": method { (input: ItemID) in
            let segments = try CoreContext.current().store.loadTranscriptTimeline(itemId: input.itemId)?.timeline.segments ?? []
            return segments.sorted { $0.startMs < $1.startMs }.map { Line(startMs: $0.startMs, endMs: $0.endMs, text: $0.text) }
        },
        "library.text": method { (input: ItemID) in try text(itemId: input.itemId, store: CoreContext.current().store) },
        "library.setFinished": method { (input: Finished) in
            let store = try CoreContext.current().store
            try ItemWrites.lock.withLock {
                if input.finished {
                    _ = try ManualItemCompletion.markComplete(itemId: input.itemId, in: store)
                } else {
                    _ = try ManualItemCompletion.markUnfinished(itemId: input.itemId, in: store)
                }
            }
            return Done()
        },

        "library.trashList": method { (_: Nothing) in
            let context = try CoreContext.current()
            return try context.store.listDeletedItemSummaries()
                .filter { !ListenBackItem.isHiddenFromListener(mediaType: $0.mediaType) }
                .map { item in
                    var row = baseRow(item)
                    row.statusLabel = "Recently deleted"
                    return row
                }
        },
        "library.trash": method { (input: IDs) in
            let store = try CoreContext.current().store
            try ItemWrites.lock.withLock { for id in input.ids { try store.moveItemToTrash(id: id) } }
            return Done()
        },
        "library.restore": method { (input: IDs) in
            let store = try CoreContext.current().store
            try ItemWrites.lock.withLock { for id in input.ids { try store.restoreItem(id: id) } }
            return Done()
        },
        "library.deleteForever": method { (input: IDs) in
            let context = try CoreContext.current()
            try await deleteForever(input.ids, context: context)
            return Removed(ids: input.ids)
        },
        "library.emptyTrash": method { (_: Nothing) in
            let context = try CoreContext.current()
            let ids = try context.store.listDeletedItemSummaries().map(\.id)
            try await deleteForever(ids, context: context)
            return Removed(ids: ids)
        },
        "library.finishDeletes": method { (_: Nothing) in
            // Removes the files of a permanent delete the app was killed in the middle of (#4227).
            let context = try CoreContext.current()
            _ = purge(context).resumePending(recordsBefore: Date(), store: context.store)
            return Done()
        },

        "library.collections": method { (_: Nothing) in
            try CoreContext.current().store.loadItemCollections().map(wire)
        },
        "library.saveCollection": method { (input: SaveCollection) in
            let store = try CoreContext.current().store
            let name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw CoreFailure("empty_name", "Give the collection a name.") }
            return try ItemWrites.lock.withLock {
                var collection: ItemCollection
                if let id = input.id, var existing = try store.loadItemCollections().first(where: { $0.id == id }) {
                    existing.name = name
                    existing.itemIDs = input.itemIds
                    existing.updatedAt = Date()
                    collection = existing
                } else {
                    collection = ItemCollection(id: input.id ?? "collection-\(UUID().uuidString.lowercased())",
                                                name: name, itemIDs: input.itemIds, createdAt: Date())
                }
                try store.saveItemCollection(collection)
                return wire(collection)
            }
        },
        "library.setAssignment": method { (input: Assignment) in
            let store = try CoreContext.current().store
            return try ItemWrites.lock.withLock {
                guard var collection = try store.loadItemCollections().first(where: { $0.id == input.id }) else {
                    throw CoreFailure("no_collection", "That collection is gone.")
                }
                // As on iPhone: only a member can be the assignment, and it moves first.
                if let itemId = input.itemId {
                    guard collection.itemIDs.contains(itemId) else { return wire(collection) }
                    collection.itemIDs = [itemId] + collection.itemIDs.filter { $0 != itemId }
                }
                collection.assignmentItemID = input.itemId
                collection.updatedAt = Date()
                try store.saveItemCollection(collection)
                return wire(collection)
            }
        },
        "library.deleteCollection": method { (input: ID) in
            try CoreContext.current().store.deleteItemCollection(id: input.id)
            return Done()
        },
    ].merging(LibraryDownloadHandlers.table) { _, _ in preconditionFailure("two handlers share a method name") }

    private static func wire(_ collection: ItemCollection) -> Collection {
        Collection(id: collection.id, name: collection.name, itemIds: collection.itemIDs,
                   assignmentItemId: collection.assignmentItemID)
    }

    // MARK: Rows

    /// A row for Kotlin beside the SessionKit row the query engine filters and sorts.
    struct Listed { var row: Row; let model: LibraryItemRow }

    static func baseRow(_ item: LibraryItemSummary) -> Row {
        Row(id: item.id, title: item.title, mediaType: item.mediaType, status: item.status,
            statusLabel: LibraryRowBuilder.statusLabel(for: item),
            author: item.author, sourceTitle: item.sourceTitle, sourceURL: item.sourceURL, createdAt: item.createdAt,
            publishedAt: item.publishedAt, mediaURL: item.media?.url, durationMs: item.media?.durationMs,
            textCharacterCount: item.textCharacterCount, deletedAt: item.deletedAt)
    }

    /// Every item outside the trash, in storage order, as the iPhone's Library builds them.
    static func rows(_ context: CoreContext) throws -> [Listed] {
        let snapshot = try LibraryReadSnapshot.read(store: context.store)
        let models = LibraryRowBuilder.rows(
            from: snapshot, context: StartupAudioContext(hasAcceptedCurrentTerms: false, hasSupertonicVoice: false))
        let summaries = Dictionary(snapshot.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let downloads = Dictionary(grouping: snapshot.downloads, by: \.itemId)
            .compactMapValues { $0.max { $0.updatedAt < $1.updatedAt } }
        let artwork = (try? Data(contentsOf: context.files.appendingPathComponent(ItemArtworkStore.fileName)))
            .flatMap { try? JSONDecoder().decode(ItemArtworkStore.self, from: $0) }
        return models.compactMap { model in
            guard let item = summaries[model.id] else { return nil }
            var row = baseRow(item)
            row.finished = model.isCompleted
            row.progress = model.continuationProgressPercent.flatMap { $0 > 0 ? Double($0) / 100 : nil }
            row.marginCount = model.marginCount
            row.friendMarginCount = model.sharedMargins.total
            row.newFriendMarginCount = model.sharedMargins.new
            row.friendLine = model.sharedMargins.total > 0 ? model.sharedMargins.senderLine : nil
            row.addedAt = model.addedAt
            row.lastListenedAt = model.lastListenedAt
            row.draftNumber = model.draftNumber
            row.olderDraft = model.isOlderDraft
            row.draftAsked = model.draftAsked
            row.canMarkUnfinished = model.canMarkUnfinished
            row.artworkURL = artwork?.recordedArtworkURL(forItem: item.id)?.absoluteString
            if let download = downloads[item.id] {
                row.downloadState = download.state.rawValue
                row.downloadError = download.failureReason
                row.downloadProgress = download.state == .downloading ? download.progress : nil
                if let path = download.localRelativePath {
                    let file = LibraryDownloadHandlers.directory(context).appendingPathComponent(path)
                    if FileManager.default.fileExists(atPath: file.path) {
                        row.downloaded = true
                        row.downloadPath = file.path
                    }
                }
            }
            return Listed(row: row, model: model)
        }
    }

    private static func libraryQuery(_ input: Query) -> LibraryQuery {
        LibraryQuery(
            query: input.query ?? "",
            contentType: input.content.flatMap(LibraryContentTypeFilter.init(rawValue:)) ?? .all,
            listeningState: input.listening.flatMap(LibraryListeningStateFilter.init(rawValue:)) ?? .all,
            offlineState: input.offline.flatMap(LibraryOfflineStateFilter.init(rawValue:)) ?? .all,
            sharedMargins: input.shared.flatMap(LibrarySharedMarginsFilter.init(rawValue:)) ?? .all,
            sort: input.sort.flatMap(LibrarySort.init(rawValue:)) ?? .recentlyAdded)
    }

    private static func listing(_ listed: [Listed], query: LibraryQuery) -> Listing {
        let byId = Dictionary(listed.map { ($0.row.id, $0.row) }, uniquingKeysWith: { first, _ in first })
        let models = listed.map(\.model)
        let chip = LibraryQueryEngine.libraryFilterChip(query: query)
        return Listing(
            items: LibraryQueryEngine.visibleLibraryItems(models, query: query).compactMap { byId[$0.id] },
            finishedHidden: LibraryQueryEngine.completedHiddenCount(models, query: query),
            caughtUp: LibraryQueryEngine.libraryIsCaughtUp(models, query: query),
            filterTitle: chip.title, filtered: chip.isNarrowing)
    }

    // MARK: Text

    /// The text Margins anchor into, cut into the passages the Timeline draws. Offsets are UTF-16. A recording with no
    /// text of its own answers with its transcript, each passage carrying the time it is said at.
    static func text(itemId: String, store: SQLiteSessionStore) throws -> Text? {
        guard try store.hasItemRow(id: itemId) else { return nil }
        let item = try store.loadItem(id: itemId)
        if let text = item.text, !text.isEmpty {
            let offsets = LibraryTextOffsets(text)
            let elements = try store.loadSourceElements(itemId: itemId)?.elements(for: text) ?? []
            let source = TimelineSourceContent(
                text: text, document: try store.loadStructuredDocument(itemId: itemId), elements: elements)
            let chapterStarts = Dictionary(
                (try store.loadListeningMap(itemId: itemId)?.chapters ?? []).map { ($0.startChar, $0.title) },
                uniquingKeysWith: { first, _ in first })
            var blocks = source.entries.map { entry in
                var block = Block(start: offsets.utf16(entry.start), end: offsets.utf16(entry.start + entry.text.count))
                switch entry.role {
                case .title: (block.kind, block.level) = ("Heading", 1)
                case .heading: (block.kind, block.level) = ("Heading", 2)
                case .footnote: block.kind = "Footnote"
                case .table: block.kind = "Table"
                default:
                    // An article has no roles; a passage that is exactly its chapter's title is that chapter's heading.
                    if chapterStarts[entry.start] == entry.text.trimmingCharacters(in: .whitespacesAndNewlines) {
                        (block.kind, block.level) = ("Heading", 2)
                    }
                }
                return block
            }
            for element in source.elements where element.kind == .picture {
                let at = offsets.utf16(element.start)
                let figure = Block(start: at, end: at, kind: "Figure", imageURL: element.url)
                blocks.insert(figure, at: blocks.firstIndex { $0.start >= at } ?? blocks.count)
            }
            return Text(itemId: itemId, text: text, blocks: blocks)
        }
        guard let timeline = try store.loadTranscriptTimeline(itemId: itemId)?.timeline, !timeline.segments.isEmpty else {
            return nil
        }
        var text = ""
        var length = 0
        var blocks: [Block] = []
        for segment in timeline.segments.sorted(by: { $0.startMs < $1.startMs }) {
            let words = segment.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !words.isEmpty else { continue }
            if !text.isEmpty { text += " "; length += 1 }
            let start = length
            text += words
            length += words.utf16.count
            blocks.append(Block(start: start, end: length, startMs: segment.startMs))
        }
        return Text(itemId: itemId, text: text, blocks: blocks)
    }

    // MARK: Permanent delete

    /// The folders a permanent delete may remove files from: the iPhone's layout under the app's private files.
    private static func purge(_ context: CoreContext) -> PermanentDeletePurge {
        let files = context.files
        let store = context.store
        func folder(_ path: String) -> URL { files.appendingPathComponent(path, isDirectory: true) }
        return PermanentDeletePurge(
            journalDirectory: folder("SpokenMargins/PurgeJournal"),
            roots: [
                .init(name: ItemOwnedFiles.preparedAudioRoot, url: folder("PreparedAudio")),
                .init(name: ItemOwnedFiles.listeningEditionsRoot, url: folder("SpokenMargins/ListeningEditions")),
                .init(name: ItemOwnedFiles.sourceDocumentsRoot, url: folder("SourceDocuments")),
                .init(name: ItemOwnedFiles.audiobooksRoot, url: folder("Audiobooks")),
                .init(name: ItemOwnedFiles.episodeMapsRoot, url: folder("SpokenMargins/EpisodeMaps")),
                .init(name: ItemOwnedFiles.itemOriginalsRoot, url: folder("ItemOriginals")),
                .init(name: ItemOwnedFiles.pdfClipsRoot, url: ImportHandlers.clipStore(context).directory),
            ],
            marginRecordings: .init(
                directory: folder("SpokenMargins"),
                resolve: { path in
                    let url = path.hasPrefix("file:") ? URL(string: path)
                        : MarginHandlers.resolve(path, files: files)
                    return url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                },
                survivingAudioPaths: { try store.allMarginAudioPaths() }))
    }

    /// `RecordingStore` keeps the whole recording here when it cuts the spoken "stop margin" off the end.
    static let untrimmedRecordings = "SpokenMargins/untrimmed-recordings"

    /// Removes trashed items for good: their rows, their downloads, the files only they owned, the listener's own
    /// recordings on them and friends' recordings that came with them. An item that isn't in the trash is refused.
    static func deleteForever(_ ids: [String], context: CoreContext) async throws {
        let store = context.store
        guard !ids.isEmpty else { return }
        for id in ids {
            guard let item = try store.loadItemSummary(id: id), item.deletedAt != nil else {
                throw CoreFailure("not_in_trash", "Move it to Recently Deleted before deleting it permanently.")
            }
        }
        let recordings = try ids.flatMap { try store.loadInterjections(itemId: $0).compactMap(\.audioPath) }
            + ids.flatMap { try store.quarantinedMarginAudioPaths(itemId: $0) }
        // What "stop margin" was cut from goes with the Margin, and never before it.
        let untrimmed = recordings.map { "\(untrimmedRecordings)/\(($0 as NSString).lastPathComponent)" }
        let assets = try ids.flatMap { try store.loadOwnedOfflineAssets(itemId: $0) } // named before any row goes
        let downloaded = try ids.compactMap { try store.loadPodcastDownload(itemId: $0)?.localRelativePath }
        let purge = purge(context)
        let finishing = try ItemWrites.lock.withLock {
            try purge.deleting(
                itemIds: ids, targets: ItemOwnedFiles.targets(forItems: ids, assets: assets),
                recordingPaths: recordings + untrimmed, recheck: purge.storeRecheck(store: store)
            ) {
                try FriendPacketFolders.deleting(
                    itemIds: ids, store: store,
                    directory: context.files.appendingPathComponent("SpokenMargins/IncomingPackages", isDirectory: true),
                    keeping: []
                ) { try store.deleteItems(ids: ids) }
            }
        }
        for name in downloaded {
            try? FileManager.default.removeItem(at: LibraryDownloadHandlers.directory(context).appendingPathComponent(name))
        }
        _ = await finishing.value
    }
}

/// One hold for a handler that reads a row, changes it and saves it, so two of them can't write over each other.
enum ItemWrites {
    static let lock = NSLock()
}

/// Converts between Swift's Character offsets (what the store and packets count) and UTF-16 (what Kotlin counts).
struct LibraryTextOffsets {
    private let starts: [Int]

    init(_ text: String) {
        var starts = [0]
        starts.reserveCapacity(text.utf8.count + 1)
        var total = 0
        for character in text {
            total += character.utf16.count
            starts.append(total)
        }
        self.starts = starts
    }

    var characterCount: Int { starts.count - 1 }

    func utf16(_ character: Int) -> Int { starts[max(0, min(character, characterCount))] }

    /// The Character that holds the UTF-16 offset, so an offset inside an emoji lands on the emoji.
    func character(utf16 offset: Int) -> Int {
        var lower = 0, upper = starts.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if starts[middle] <= offset { lower = middle + 1 } else { upper = middle }
        }
        return max(0, lower - 1)
    }
}
