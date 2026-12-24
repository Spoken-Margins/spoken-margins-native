import Foundation
import SessionKit
import SessionKitPersistence
import SessionKitSharing

/// The model's side of placing a friend's podcast Margins in a streamed copy, and of recording landmark clips for the
/// listener's own (#6017). The work lives in `StreamedPodcastLandmarks`; this builds it and forwards two moments to it.
extension Gate1AppModel {
    func makeStreamedPodcastLandmarks() -> StreamedPodcastLandmarks {
        StreamedPodcastLandmarks(dependencies: .init(
            store: { [weak self] in self?.store },
            localFileURL: { [weak self] itemId in
                self?.importedPodcastRecipientLocalURLs[itemId] ?? self?.podcastDownloadCoordinator?.validatedLocalURL(for: itemId)
            },
            isConstrained: { [weak self] in self?.connectivity.isConstrained ?? true },
            currentSessionId: { [weak self] in self?.snapshot.sessionId },
            playSessionFrom: { [weak self] itemId, url in self?.playSessionFromPinnedCopy(itemId: itemId, url: url) ?? false },
            sessionPlays: { [weak self] itemId, url in
                self?.engine?.mediaSessionPlays(itemId: itemId, playbackURL: url.absoluteString) == true
            },
            sessionStreams: { [weak self] itemId in self?.engine?.mediaSessionStreams(itemId: itemId) == true },
            applicationSupportDirectory: { [weak self] in try? self?.applicationSupportDirectory() },
            refresh: { [weak self] itemId in
                guard let self else { return }
                if self.selectedItem.id == itemId { self.refreshSelectedItemInBackground() }
                self.refreshMarginRowsInBackground(forItem: itemId)
            },
            recordDiagnostic: { [weak self] key, value in self?.diagnostics[key] = value }
        ))
    }

    /// Moves the active session to the pinned copy at the same moment, then lets the override go, so this session keeps
    /// the copy and the next one starts from the publisher's address again (an address may stop working; it is pinned
    /// afresh each session). A download that finished meanwhile keeps its own override.
    private func playSessionFromPinnedCopy(itemId: String, url: URL) -> Bool {
        guard let engine else { return false }
        // A background step: a refusal keeps the original playing and never shows the listener an error.
        guard let moved = try? engine.updatePlaybackTransport(itemId: itemId, playbackURL: url.absoluteString, replaceActivePlayback: true)
        else { return false }
        snapshot = moved
        let plays = engine.mediaSessionPlays(itemId: itemId, playbackURL: url.absoluteString) == true
        let local = importedPodcastRecipientLocalURLs[itemId] ?? podcastDownloadCoordinator?.validatedLocalURL(for: itemId)
        _ = try? engine.updatePlaybackTransport(itemId: itemId, playbackURL: local?.absoluteString, replaceActivePlayback: false)
        return plays
    }

    /// After a Margin is saved on a podcast: its landmark clips, from the copy this session plays, for the next share.
    func recordLandmarkClipsForNewestMargin() {
        guard let store, let sessionId = snapshot.sessionId, let itemId = snapshot.itemId else { return }
        Task { [weak self] in
            let newest = await Task.detached(priority: .utility) {
                (try? store.loadInterjections(sessionId: sessionId))?.max { $0.createdAt < $1.createdAt }
            }.value
            guard let self, let newest, newest.itemId == itemId, let mediaTimeMs = newest.anchor.mediaTimeMs else { return }
            self.streamedPodcastLandmarks.marginSaved(
                itemId: itemId, sessionId: sessionId, interjectionId: newest.id, mediaTimeMs: mediaTimeMs)
        }
    }

    /// The landmark clips to send with each Margin, when this phone recorded them at the time it goes out at, read off
    /// the main thread before the packet is built. Keyed by the Margin's id.
    func savedLandmarkClips(for drafts: [ShareInterjectionDraft]) async -> [String: LandmarkClipPair] {
        guard let support = try? applicationSupportDirectory() else { return [:] }
        let margins = drafts.map { ($0.interjection.id, $0.interjection.sessionId, $0.interjection.anchor.mediaTimeMs) }
        return await Task.detached(priority: .userInitiated) { () -> [String: LandmarkClipPair] in
            var clips: [String: LandmarkClipPair] = [:]
            for (id, sessionId, mediaTimeMs) in margins {
                clips[id] = StreamedPodcastLandmarks.savedClips(
                    applicationSupport: support, sessionId: sessionId, interjectionId: id, mediaTimeMs: mediaTimeMs)
            }
            return clips
        }.value
    }
}
