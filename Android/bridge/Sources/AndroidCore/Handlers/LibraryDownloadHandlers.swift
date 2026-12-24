import Foundation
import SessionKit
import SessionKitPersistence

/// The records of downloaded episodes. Kotlin moves the bytes (`EpisodeDownloads`); what may download, what a
/// finished file must pass and what makes room for it are the iPhone's rules.
/// (Part of the Library piece; its own file only for length. `LibraryHandlers.table` includes this table.)
enum LibraryDownloadHandlers {
    struct Start: Decodable {
        let itemId: String
        /// The listener asked, as opposed to the app keeping what they are listening to.
        let userInitiated: Bool
        /// "wifi", "cellular", "other" or "unavailable".
        let transport: String
        /// The setting "Download on Wi-Fi only".
        let wifiOnly: Bool
    }
    struct Plan: Encodable {
        /// "download", "waitForWiFi", "streamOnly", or "none" when there is nothing to fetch.
        let action: String
        var url: String?
    }
    struct Progress: Decodable { let itemId: String; let bytes: Int64; let expected: Int64? }
    struct Finished: Decodable { let itemId: String; let path: String; let ok: Bool; let limitBytes: Int64? }
    struct Failed: Decodable { let itemId: String; let reason: String }
    struct ItemID: Decodable { let itemId: String }
    struct Budget: Decodable { let limitBytes: Int64 }
    struct Waiting: Encodable { let itemId: String }
    struct Evicted: Encodable { let evicted: [String] }

    static func directory(_ context: CoreContext) -> URL {
        context.files.appendingPathComponent("PodcastAudio", isDirectory: true)
    }

    private static func transport(_ name: String) -> PodcastNetworkTransport {
        switch name {
        case "wifi": .wifi
        case "cellular": .cellular
        case "unavailable": .unavailable
        default: .other
        }
    }

    private static func record(_ itemId: String, store: SQLiteSessionStore) throws -> PodcastDownloadRecord {
        guard let record = try store.loadPodcastDownload(itemId: itemId) else {
            throw CoreFailure("no_download", "There is no download for this item.")
        }
        return record
    }

    private static func save(_ record: PodcastDownloadRecord, store: SQLiteSessionStore) throws {
        var record = record
        record.updatedAt = Date()
        try store.savePodcastDownload(record)
    }

    static let table: [String: CoreHandler] = [
        "library.downloadStart": method { (input: Start) in try start(input, context: CoreContext.current()) },
        "library.downloadFinished": method { (input: Finished) in try finish(input, context: CoreContext.current()) },
        "library.downloadProgress": method { (input: Progress) in
            let store = try CoreContext.current().store
            try ItemWrites.lock.withLock {
                // A removal or a finish that landed first wins: progress never brings a download back.
                guard var record = try store.loadPodcastDownload(itemId: input.itemId), record.state == .downloading else { return }
                record.bytesWritten = input.bytes
                record.expectedBytes = input.expected
                try save(record, store: store)
            }
            return Nothing()
        },
        "library.downloadFailed": method { (input: Failed) in
            let context = try CoreContext.current()
            let store = context.store
            try ItemWrites.lock.withLock {
                guard let record = try store.loadPodcastDownload(itemId: input.itemId), record.state == .downloading else { return }
                try save(record.failing(reason: input.reason, retainedFileSize: nil), store: store)
            }
            return Nothing()
        },
        "library.removeDownload": method { (input: ItemID) in
            let context = try CoreContext.current()
            try ItemWrites.lock.withLock {
                guard let record = try context.store.loadPodcastDownload(itemId: input.itemId) else { return }
                try discard(record, context: context)
            }
            return Nothing()
        },
        // The listener's storage budget, kept where iPhone keeps it so a download that finishes with the app closed
        // obeys it too. A smaller one takes effect at once.
        "library.trimDownloads": method { (input: Budget) in try trim(limitBytes: input.limitBytes, context: CoreContext.current()) },
        "library.downloadsWaiting": method { (_: Nothing) in
            // For launch and for the network coming back: what a killed app or a lost Wi-Fi left unfinished.
            try CoreContext.current().store.loadPodcastDownloads()
                .filter { $0.state == .waitingForWiFi || $0.state == .downloading }
                .map { Waiting(itemId: $0.itemId) }
        },
    ]

    static func start(_ input: Start, context: CoreContext) throws -> Plan {
        let store = context.store
        return try ItemWrites.lock.withLock {
            let item = try store.loadItem(id: input.itemId)
            guard item.deletedAt == nil, let media = item.media, let address = media.url, let url = URL(string: address),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return Plan(action: "none") }
            var record = try store.loadPodcastDownload(itemId: item.id)
                ?? PodcastDownloadRecord(id: "podcast-download-\(item.id)", itemId: item.id,
                                         remoteURL: address, state: .streamingOnly)
            if record.state == .availableOffline, let path = record.localRelativePath,
               FileManager.default.fileExists(atPath: directory(context).appendingPathComponent(path).path) {
                return Plan(action: "none")
            }
            guard let secure = PodcastDownloadTransportURLPolicy.secureURL(for: url) else {
                try save(record.failing(reason: "The podcast audio URL does not support a secure HTTP connection.",
                                        retainedFileSize: nil), store: store)
                return Plan(action: "none")
            }
            record.remoteURL = secure.absoluteString
            record.failureReason = nil
            var action = PodcastDownloadPolicy.action(for: transport(input.transport), userInitiated: input.userInitiated)
            if !input.wifiOnly, input.transport != "unavailable" { action = .download }
            record.state = switch action {
            case .download: .downloading
            case .waitForWiFi: .waitingForWiFi
            case .streamOnly: .streamingOnly
            }
            record.bytesWritten = 0
            try save(record, store: store)
            try store.saveAudioAsset(AudioAsset(id: "podcast-remote-\(item.id)", itemId: item.id,
                audioSourceType: .remoteStream, availability: .remote, url: secure.absoluteString))
            return Plan(action: "\(action)", url: secure.absoluteString)
        }
    }

    static func finish(_ input: Finished, context: CoreContext) throws -> Evicted {
        let store = context.store
        let folder = directory(context)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staged = URL(fileURLWithPath: input.path)
        return try ItemWrites.lock.withLock {
            // Removed while it was coming down: the file goes and nothing is published.
            guard var record = try store.loadPodcastDownload(itemId: input.itemId), record.state == .downloading else {
                try? FileManager.default.removeItem(at: staged)
                return Evicted(evicted: [])
            }
            let name = "\(UUID().uuidString).\(staged.pathExtension.isEmpty ? "audio" : staged.pathExtension)"
            let destination = folder.appendingPathComponent(name)
            let size: Int64
            do {
                size = try PodcastDownloadAdoption.adopt(stagedURL: staged, responseOK: input.ok, to: destination)
            } catch {
                try save(record.failing(reason: (error as? LocalizedError)?.errorDescription ?? "The download failed.",
                                        retainedFileSize: nil), store: store)
                return Evicted(evicted: [])
            }
            let previous = record.localRelativePath
            record = record.adoptingFile(named: name, size: size)
            record.updatedAt = Date()
            try PodcastDownloadAdoption.publish(
                asset: AudioAsset(id: "podcast-local-\(input.itemId)", itemId: input.itemId,
                    audioSourceType: .nativeMediaFile, availability: .localPhone, filePath: name),
                record: record, in: store)
            try store.saveOwnedOfflineAsset(OwnedOfflineAsset(
                id: "podcast-offline-\(input.itemId)", itemId: input.itemId, category: .podcast,
                relativePath: "PodcastAudio/\(name)", byteCount: size, isReproducible: true))
            if let previous, previous != name { try? FileManager.default.removeItem(at: folder.appendingPathComponent(previous)) }
            let limit = try input.limitBytes ?? store.loadOfflineStorageBudget().limitBytes
            return try evict(downTo: limit, protecting: [input.itemId], context: context)
        }
    }

    static func trim(limitBytes: Int64, context: CoreContext) throws -> Evicted {
        let store = context.store
        return try ItemWrites.lock.withLock {
            try store.saveOfflineStorageBudget(OfflineStorageBudget(limitBytes: limitBytes))
            // The episode listened to last may be the one playing now.
            let latest = try store.loadPodcastDownloads().filter { $0.lastPlayedAt != nil }
                .max { $0.lastPlayedAt! < $1.lastPlayedAt! }
            return try evict(downTo: limitBytes, protecting: Set([latest?.itemId].compactMap { $0 }), context: context)
        }
    }

    private static func evict(downTo limit: Int64, protecting: Set<String>, context: CoreContext) throws -> Evicted {
        let old = PodcastCacheEvictionPlanner.recordsToEvict(
            from: try context.store.loadPodcastDownloads(), limitBytes: limit, protectedItemIds: protecting)
        for record in old { try discard(record, context: context) }
        return Evicted(evicted: old.map(\.itemId))
    }

    /// Takes a downloaded file off the phone and leaves the episode streamable.
    private static func discard(_ record: PodcastDownloadRecord, context: CoreContext) throws {
        if let path = record.localRelativePath {
            try? FileManager.default.removeItem(at: directory(context).appendingPathComponent(path))
        }
        try context.store.deleteAudioAsset(id: "podcast-local-\(record.itemId)")
        try context.store.deleteOwnedOfflineAsset(id: "podcast-offline-\(record.itemId)")
        try save(record.evicted(), store: context.store)
    }
}
