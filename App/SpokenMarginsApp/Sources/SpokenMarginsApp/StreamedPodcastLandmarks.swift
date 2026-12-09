import CryptoKit
import Foundation
import SessionKit
import SessionKitAudio
import SessionKitPersistence

/// Places a friend's podcast Margins in the copy the listener is streaming, and records the listener's own Margins'
/// landmark clips from it, without downloading the episode (#6017).
///
/// A podcast with dynamic ads answers each request with another file, so a session that streams first asks the
/// publisher once where the episode is (a one-byte Range request that follows the redirects) and moves its player to
/// that final address, which holds one copy. The clips and the placement then read small byte ranges of the same file.
/// The address is kept in memory for this session only: never stored, logged or put in a packet or share link. A
/// downloaded episode keeps today's path (`ImportedPodcastPlacementCoordinator`); nothing here runs on Low Data Mode.
@MainActor
final class StreamedPodcastLandmarks {
    struct Dependencies {
        let store: () -> SQLiteSessionStore?
        /// The episode's downloaded file, when there is one: then nothing here runs.
        let localFileURL: (String) -> URL?
        let isConstrained: () -> Bool
        let currentSessionId: () -> String?
        /// Moves the session's player to `url` at the same moment and keeps it there for this session only. True when
        /// the session now plays `url`.
        let playSessionFrom: (_ itemId: String, _ url: URL) -> Bool
        /// Whether the session on the item plays this file (a downloaded episode the listener is hearing).
        let sessionPlays: (_ itemId: String, _ url: URL) -> Bool
        let applicationSupportDirectory: () -> URL?
        let refresh: (_ itemId: String) -> Void
        let recordDiagnostic: (_ key: String, _ value: String) -> Void
    }

    struct PinnedCopy: Equatable {
        let itemId: String
        let sessionId: String
        let url: URL
        let totalBytes: Int
    }

    static let algorithmVersion = "landmark-stream.v1"
    static let clipsFileName = "landmark-clips.json"

    private let deps: Dependencies
    private(set) var pinned: PinnedCopy?
    private var work: Task<Void, Never>?
    /// The copy each item's friend Margins were last placed on, so a resume on the same copy doesn't scan again.
    private var placedOn: [String: PinnedCopy] = [:]

    init(dependencies: Dependencies) {
        deps = dependencies
    }

    // MARK: Session start: pin, then place

    func sessionChanged(itemId: String?, sessionId: String?) {
        work?.cancel()
        work = nil
        pinned = nil
        guard let itemId, let sessionId, let store = deps.store(),
              let item = try? store.loadItem(id: itemId),
              item.media?.sourceType == .remoteStream,
              let original = item.media?.url.flatMap(URL.init(string:)),
              ["http", "https"].contains(original.scheme?.lowercased() ?? ""),
              deps.localFileURL(itemId) == nil,
              !deps.isConstrained() else { return }
        work = Task { [weak self] in
            guard let resolved = await Self.resolve(original) else {
                self?.deps.recordDiagnostic("landmarkStream:\(itemId)", "not_pinned")
                return
            }
            guard let self, !Task.isCancelled, self.deps.currentSessionId() == sessionId,
                  self.deps.localFileURL(itemId) == nil else { return }
            if resolved.url != original, !self.deps.playSessionFrom(itemId, resolved.url) {
                self.deps.recordDiagnostic("landmarkStream:\(itemId)", "player_kept_original")
                return
            }
            let copy = PinnedCopy(itemId: itemId, sessionId: sessionId, url: resolved.url, totalBytes: resolved.totalBytes)
            self.pinned = copy
            await self.placeFriendMargins(on: copy)
        }
    }

    private func placeFriendMargins(on copy: PinnedCopy) async {
        guard placedOn[copy.itemId]?.url != copy.url || placedOn[copy.itemId]?.totalBytes != copy.totalBytes,
              let store = deps.store() else { return }
        let itemId = copy.itemId
        let work = Self.landmarkWork(store: store, itemId: itemId)
        guard !work.isEmpty else { return }
        // Placements from another copy no longer hold: the Margins go back to the sender's time while this one is read.
        Self.save(store: store, itemId: itemId, edition: Self.editionId(copy), placements: [:])
        deps.refresh(itemId)
        let requests = work.flatMap { _, records in
            records.compactMap { record -> LandmarkPlacementRequest? in
                guard let pair = record.landmarkClips, let senderMs = record.anchorEvidence.mediaTimeMs else { return nil }
                return LandmarkFingerprintArtifact.request(
                    marginId: record.id, senderMediaTimeMs: senderMs,
                    entry: .init(packageScopedId: record.packageScopedId, clip: pair.clip, after: pair.after))
            }
        }
        let placer = LandmarkStreamPlacer(
            totalBytes: copy.totalBytes,
            fetch: Self.rangeReader(copy.url, totalBytes: copy.totalBytes),
            decode: { try LandmarkAudioDecoder.decode8k($0) }
        )
        let report = await Task.detached(priority: .utility) { await placer.place(requests) }.value
        guard !Task.isCancelled, pinned == copy else { return }
        var placements: [String: LandmarkPlacementOutcome] = [:]
        for (id, outcome) in report.outcomes { placements[id] = outcome }
        Self.save(store: store, itemId: itemId, edition: Self.editionId(copy), placements: placements)
        placedOn[itemId] = copy
        let placed = placements.values.filter { $0.listenerMediaTimeMs != nil }.count
        deps.recordDiagnostic("landmarkStream:\(itemId)",
                              "placed \(placed) of \(requests.count), \(report.bytesFetched / 1_024) KB, \(report.stopReason ?? "done")")
        deps.refresh(itemId)
    }

    /// Imported podcast layers on the item whose Margins carry landmark clips.
    nonisolated static func landmarkWork(store: SQLiteSessionStore, itemId: String) -> [(ImportedCommentaryLayer, [ImportedCommentaryInterjection])] {
        let layers = (try? store.loadImportedCommentaryLayers(itemId: itemId)) ?? []
        return ImportedPodcastPlacement.podcastLayerRecords(layers: layers) { try? store.loadImportedCommentaryInterjections(layerId: $0.id) }
            .filter { _, records in records.contains { $0.landmarkClips != nil } }
    }

    /// Writes each placed Margin at its place in this copy, and puts any Margin an earlier copy placed back to the
    /// sender's time. Margins placed another way (a downloaded file, the listener) are left as they are.
    nonisolated static func save(store: SQLiteSessionStore, itemId: String, edition: String, placements: [String: LandmarkPlacementOutcome]) {
        for (layer, records) in landmarkWork(store: store, itemId: itemId) {
            var layer = layer
            var changed = false
            let updated = records.map { record -> ImportedCommentaryInterjection in
                var record = record
                if let ms = placements[record.id]?.listenerMediaTimeMs {
                    record.resolution = ImportedAnchorResolution(
                        evidenceClass: .acousticVerified, localMediaTimeMs: ms, confidence: 1, algorithmVersion: algorithmVersion)
                    changed = true
                } else if record.resolution.algorithmVersion == algorithmVersion {
                    record.resolution = ImportedAnchorResolution(evidenceClass: .unresolved)
                    changed = true
                }
                return record
            }
            guard changed else { continue }
            layer.resolvedRecipientEditionSHA256 = edition
            layer.sourceResolutionStatus = ImportedPodcastPlacement.layerStatus(for: updated.map(\.resolution))
            _ = try? store.savePlacementResult(of: layer, records: updated)
        }
    }

    /// Stands for the streamed copy where an edition digest goes, so a later downloaded file never reads as the same
    /// edition. A hash: the address itself is never stored.
    nonisolated static func editionId(_ copy: PinnedCopy) -> String {
        SHA256.hash(data: Data("landmark-stream|\(copy.url.absoluteString)|\(copy.totalBytes)".utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    // MARK: The listener's own Margins

    /// Records the clips around a Margin the listener just saved, from the copy their session plays: the pinned stream,
    /// or the downloaded file they are hearing. Kept beside the Margin's other anchor evidence for the next share.
    func marginSaved(itemId: String, sessionId: String, interjectionId: String, mediaTimeMs: Int) {
        guard let support = deps.applicationSupportDirectory() else { return }
        let source: (totalBytes: Int, fetch: LandmarkStreamPlacer.Fetch)
        if let copy = pinned, copy.itemId == itemId, copy.sessionId == sessionId {
            guard !deps.isConstrained() else { return }
            source = (copy.totalBytes, Self.rangeReader(copy.url, totalBytes: copy.totalBytes))
        } else if let file = deps.localFileURL(itemId), deps.sessionPlays(itemId, file),
                  let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue {
            source = (size, Self.fileReader(file))
        } else {
            return
        }
        let directory = PodcastAnchorEvidencePaths.directory(applicationSupport: support, sessionId: sessionId, interjectionId: interjectionId)
        Task.detached(priority: .utility) {
            guard let pair = await LandmarkClipRecorder.record(
                atMs: mediaTimeMs, totalBytes: source.totalBytes, fetch: source.fetch,
                decode: { try LandmarkAudioDecoder.decode8k($0) }) else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(SavedClips(mediaTimeMs: mediaTimeMs, clips: pair)) {
                try? data.write(to: directory.appending(path: clipsFileName), options: .atomic)
            }
        }
    }

    struct SavedClips: Codable {
        let mediaTimeMs: Int
        let clips: LandmarkClipPair
    }

    /// The clips recorded for a Margin, when they were cut at the time it is shared at (a moved Margin has none).
    nonisolated static func savedClips(applicationSupport: URL, sessionId: String, interjectionId: String, mediaTimeMs: Int?) -> LandmarkClipPair? {
        let url = PodcastAnchorEvidencePaths.directory(applicationSupport: applicationSupport, sessionId: sessionId, interjectionId: interjectionId)
            .appending(path: clipsFileName)
        guard let mediaTimeMs, let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(SavedClips.self, from: data),
              saved.mediaTimeMs == mediaTimeMs else { return nil }
        return saved.clips
    }

    // MARK: Network and file reads

    /// The final address after redirects and the file's length, from a one-byte Range request. No cookies.
    nonisolated static func resolve(_ url: URL) async -> (url: URL, totalBytes: Int)? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 206,
              let final = http.url, ["http", "https"].contains(final.scheme?.lowercased() ?? ""),
              let total = totalFromContentRange(http.value(forHTTPHeaderField: "Content-Range")) else { return nil }
        return (final, total)
    }

    nonisolated static func totalFromContentRange(_ header: String?) -> Int? {
        guard let header, let slash = header.lastIndex(of: "/"),
              header.lowercased().hasPrefix("bytes "),
              let total = Int(header[header.index(after: slash)...].trimmingCharacters(in: .whitespaces)), total > 0 else { return nil }
        return total
    }

    /// Reads `[start, end)` of the pinned copy. Throws unless the answer is a 206 with exactly those bytes and the same
    /// total, so bytes of another copy are never read as this one.
    nonisolated static func rangeReader(_ url: URL, totalBytes: Int) -> LandmarkStreamPlacer.Fetch {
        { range in
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 206, data.count == range.count,
                  totalFromContentRange(http.value(forHTTPHeaderField: "Content-Range")) == totalBytes else {
                throw URLError(.badServerResponse)
            }
            return [UInt8](data)
        }
    }

    nonisolated static func fileReader(_ url: URL) -> LandmarkStreamPlacer.Fetch {
        { range in
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: UInt64(range.lowerBound))
            let data = try handle.read(upToCount: range.count) ?? Data()
            guard data.count == range.count else { throw CocoaError(.fileReadCorruptFile) }
            return [UInt8](data)
        }
    }

    /// No cookies, no cache, nothing kept: the publisher sees an ordinary audio request.
    nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.allowsConstrainedNetworkAccess = false
        return URLSession(configuration: configuration)
    }()
}
