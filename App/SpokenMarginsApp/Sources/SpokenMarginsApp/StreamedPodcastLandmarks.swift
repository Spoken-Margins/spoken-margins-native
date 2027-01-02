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
        /// The episode's downloaded file, when there is one: then nothing here runs unless the session streams anyway.
        let localFileURL: (String) -> URL?
        let isConstrained: () -> Bool
        let currentSessionId: () -> String?
        /// Moves the session's player to `url` at the same moment and keeps it there for this session only. True when
        /// the session now plays `url`.
        let playSessionFrom: (_ itemId: String, _ url: URL) -> Bool
        /// Whether the session on the item plays this file (a downloaded episode the listener is hearing).
        let sessionPlays: (_ itemId: String, _ url: URL) -> Bool
        /// Whether the session on the item streams (its own address or a pinned copy), even after a download finished
        /// mid-session. False when the session can't say.
        let sessionStreams: (_ itemId: String) -> Bool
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

    nonisolated static let algorithmVersion = "landmark-stream.v1"
    nonisolated static let clipsFileName = "landmark-clips.json"

    private let deps: Dependencies
    private(set) var pinned: PinnedCopy?
    private var work: Task<Void, Never>?
    /// What was found and searched on the copy each item's friend Margins were last placed on, so a session on the same
    /// copy writes the placements again and goes on with the rest, reading nothing twice. Memory only.
    private var placedOn: [String: (copy: PinnedCopy, progress: LandmarkPlacementProgress)] = [:]

    init(dependencies: Dependencies) {
        deps = dependencies
    }

    // MARK: Session start: pin, then place

    /// Every session start first puts the item's stream placements back to the sender's time, before anything can
    /// return early: a placement holds only for the copy it was found on, and a new session may stream another copy
    /// (Low Data Mode, a refused pin or a download change nothing else). Only a fresh pin of the same copy, or a new
    /// scan, places them again.
    func sessionChanged(itemId: String?, sessionId: String?) {
        let previous = work
        previous?.cancel()
        work = nil
        pinned = nil
        guard let itemId, let sessionId, let store = deps.store() else { return }
        work = Task { [weak self] in
            // The earlier session's scan is cancelled; a save it had already begun lands before this reset, never after.
            await previous?.value
            // The Library reads and writes stay off the main actor.
            let (cleared, original) = await Task.detached(priority: .userInitiated) { () -> (Bool, URL?) in
                let cleared = Self.save(store: store, itemId: itemId, placements: [:])
                guard let item = try? store.loadItem(id: itemId), item.media?.sourceType == .remoteStream,
                      let url = item.media?.url.flatMap(URL.init(string:)),
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return (cleared, nil) }
                return (cleared, url)
            }.value
            guard let self, !Task.isCancelled else { return }
            if cleared { self.deps.refresh(itemId) }
            guard let original, self.streams(itemId), !self.deps.isConstrained() else { return }
            guard let resolved = await Self.resolve(original) else {
                self.deps.recordDiagnostic("landmarkStream:\(itemId)", "not_pinned")
                return
            }
            guard !Task.isCancelled, self.deps.currentSessionId() == sessionId,
                  self.streams(itemId) else { return }
            if resolved.url != original, !self.deps.playSessionFrom(itemId, resolved.url) {
                self.deps.recordDiagnostic("landmarkStream:\(itemId)", "player_kept_original")
                return
            }
            let copy = PinnedCopy(itemId: itemId, sessionId: sessionId, url: resolved.url, totalBytes: resolved.totalBytes)
            self.pinned = copy
            await self.placeFriendMargins(on: copy, store: store)
        }
    }

    /// Whether this session's landmark work runs on the stream: no downloaded file, or one that finished while the session
    /// streams the publisher's address ("Play now" streams while it downloads). The session keeps the stream it started
    /// with, so the Margins saved on it need clips from that copy (`StreamedCopyPinRule`).
    private func streams(_ itemId: String) -> Bool {
        StreamedCopyPinRule.pins(
            hasDownloadedFile: deps.localFileURL(itemId) != nil,
            sessionStreamsOriginal: deps.sessionStreams(itemId))
    }

    private func placeFriendMargins(on copy: PinnedCopy, store: SQLiteSessionStore) async {
        let itemId = copy.itemId
        let isCurrent: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.pinned == copy && !(self.work?.isCancelled ?? true)
        }
        let refreshIfCurrent: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, isCurrent() else { return }
            self.deps.refresh(itemId)
        }
        var progress = LandmarkPlacementProgress()
        if let earlier = placedOn[itemId], earlier.copy.url == copy.url, earlier.copy.totalBytes == copy.totalBytes {
            // The same copy as last time: its placements hold again at once, and the scan goes on from where it was.
            progress = earlier.progress
            let placements = progress.placements
            await Task.detached(priority: .userInitiated) { Self.save(store: store, itemId: itemId, placements: placements) }.value
            refreshIfCurrent()
        }
        let requests = await Task.detached(priority: .utility) { () -> [LandmarkPlacementRequest] in
            Self.landmarkWork(store: store, itemId: itemId).flatMap { _, records in
                records.compactMap { record -> LandmarkPlacementRequest? in
                    guard Self.isOurs(record), let pair = record.landmarkClips,
                          let senderMs = record.anchorEvidence.mediaTimeMs else { return nil }
                    return LandmarkFingerprintArtifact.request(
                        marginId: record.id, senderMediaTimeMs: senderMs,
                        entry: .init(packageScopedId: record.packageScopedId, clip: pair.clip, after: pair.after))
                }
            }
        }.value
        guard !requests.isEmpty, !Task.isCancelled, isCurrent() else { return }
        // Each Margin is saved at its place as soon as it is found, first to last, so the listener reaches it there
        // even while later Margins are still being read. Nothing is saved once this copy is no longer the one playing,
        // and a cancelled session stops the scan itself.
        let found = PlacedSoFar(progress.placements)
        let earlierProgress = progress
        let (url, totalBytes) = (copy.url, copy.totalBytes)
        let scan = Task.detached(priority: .utility) {
            // Built here so its reads and decoding sit off the main thread, where they run.
            let placer = LandmarkStreamPlacer(
                totalBytes: totalBytes,
                fetch: { range in
                    try Task.checkCancellation()
                    return try await Self.rangeReader(url, totalBytes: totalBytes)(range)
                },
                decode: { try LandmarkAudioDecoder.decode8k($0) }
            )
            return await placer.place(requests, progress: earlierProgress) { marginId, ms in
                guard !Task.isCancelled, await isCurrent() else { return }
                let placements = await found.adding(marginId, ms)
                Self.save(store: store, itemId: itemId, placements: placements)
                await refreshIfCurrent()
            }
        }
        let report = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
        // Kept even when the scan was cut short (a network error, the byte cap, another item): it holds for this copy.
        placedOn[itemId] = (copy, report.progress)
        guard !Task.isCancelled, isCurrent() else { return }
        let placed = report.outcomes.values.filter { $0.listenerMediaTimeMs != nil }.count
        deps.recordDiagnostic("landmarkStream:\(itemId)",
                              "placed \(placed) of \(requests.count), \(report.bytesFetched / 1_024) KB, \(report.stopReason ?? "done")")
    }

    /// The placements found so far in one scan.
    private actor PlacedSoFar {
        private var placements: [String: Int]
        init(_ placements: [String: Int]) { self.placements = placements }
        func adding(_ marginId: String, _ ms: Int) -> [String: Int] {
            placements[marginId] = ms
            return placements
        }
    }

    /// A Margin this path may place: not yet placed, placed by an earlier stream scan, or placed only as a guess from
    /// the words on one side of it (#6398), which a landmark match in the audio outranks. One placed another way (a
    /// downloaded file's pass, the listener moving it) is left as it is. A guess the scan doesn't find stays a guess.
    nonisolated static func isOurs(_ record: ImportedCommentaryInterjection) -> Bool {
        record.resolution.localMediaTimeMs == nil || record.resolution.algorithmVersion == algorithmVersion
            || record.resolution.algorithmVersion == ImportedAnchorResolution.oneSidedTranscriptAlgorithmVersion
    }

    /// Imported podcast layers on the item whose Margins carry landmark clips.
    nonisolated static func landmarkWork(store: SQLiteSessionStore, itemId: String) -> [(ImportedCommentaryLayer, [ImportedCommentaryInterjection])] {
        let layers = (try? store.loadImportedCommentaryLayers(itemId: itemId)) ?? []
        return ImportedPodcastPlacement.podcastLayerRecords(layers: layers) { try? store.loadImportedCommentaryInterjections(layerId: $0.id) }
            .filter { _, records in records.contains { $0.landmarkClips != nil } }
    }

    /// Writes each placed Margin at its place in this copy, and puts any Margin an earlier stream scan placed back to
    /// the sender's time. Margins placed another way are left as they are. The layer's edition is never set here: a
    /// Margin not placed keeps today's "not placed yet" wording, and a downloaded file's pass still runs.
    @discardableResult
    nonisolated static func save(store: SQLiteSessionStore, itemId: String, placements: [String: Int]) -> Bool {
        var any = false
        for (layer, records) in landmarkWork(store: store, itemId: itemId) {
            var layer = layer
            var changed = false
            let updated = records.map { record -> ImportedCommentaryInterjection in
                var record = record
                guard isOurs(record) else { return record }
                if let ms = placements[record.id] {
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
            layer.sourceResolutionStatus = ImportedPodcastPlacement.layerStatus(for: updated.map(\.resolution))
            _ = try? store.savePlacementResult(of: layer, records: updated)
            any = true
        }
        return any
    }

    // MARK: The listener's own Margins

    /// Records the clips around a Margin the listener just saved, from the copy their session plays: the pinned stream,
    /// or the downloaded file they are hearing. Kept beside the Margin's other anchor evidence for the next share.
    func marginSaved(itemId: String, sessionId: String, interjectionId: String, mediaTimeMs: Int) {
        guard let support = deps.applicationSupportDirectory() else { return }
        var streamed: (url: URL, totalBytes: Int)?
        var playedFile: URL?
        if let copy = pinned, copy.itemId == itemId, copy.sessionId == sessionId {
            guard !deps.isConstrained() else { return }
            streamed = (copy.url, copy.totalBytes)
        } else if let file = deps.localFileURL(itemId), deps.sessionPlays(itemId, file) {
            playedFile = file
        } else {
            return
        }
        let (stream, file) = (streamed, playedFile)
        let directory = PodcastAnchorEvidencePaths.directory(applicationSupport: support, sessionId: sessionId, interjectionId: interjectionId)
        // Every file and network read runs here, off the main thread.
        Task.detached(priority: .utility) {
            await Self.recordClips(stream: stream, file: file, atMs: mediaTimeMs, into: directory)
        }
    }

    private nonisolated static func recordClips(stream: (url: URL, totalBytes: Int)?, file: URL?, atMs mediaTimeMs: Int, into directory: URL) async {
        let source: (totalBytes: Int, fetch: LandmarkStreamPlacer.Fetch)
        if let stream {
            source = (stream.totalBytes, rangeReader(stream.url, totalBytes: stream.totalBytes))
        } else if let file, let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.intValue {
            source = (size, fileReader(file))
        } else {
            return
        }
        guard let pair = await LandmarkClipRecorder.record(
            atMs: mediaTimeMs, totalBytes: source.totalBytes, fetch: source.fetch,
            decode: { try LandmarkAudioDecoder.decode8k($0) }) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(SavedClips(mediaTimeMs: mediaTimeMs, clips: pair)) {
            try? data.write(to: directory.appending(path: clipsFileName), options: .atomic)
        }
    }

    struct SavedClips: Codable, Sendable {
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
