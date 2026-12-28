import Foundation
import SessionKit
import SessionKitPersistence

/// Listening for an "About here" podcast stop after the listener goes to it (#6505, rules in `StopHearing`). The player
/// is never moved: the listener is already listening where they asked to be.
extension Gate1AppModel {
    func hearStopAfterGoingToIt(_ row: SharedMarginRow) {
        guard !StopHearingGate.isSuppressed, row.layer.isStopLayer, let itemId = row.layer.itemId,
              !recordingNavigationIsLocked,
              // Without Speech Recognition nothing can be heard: not counted as a try, so allowing it works next tap.
              SpeechRecognitionAccess.isAuthorized else { return }
        let localURL = importedPodcastRecipientLocalURLs[itemId] ?? podcastDownloadCoordinator?.validatedLocalURL(for: itemId)
        // Which copy this is: a download's size, so a replaced file is heard again.
        let copy = localURL.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.map(String.init)
        guard let request = StopHearing.request(for: row.interjection, in: row.layer, copy: copy) else { return }
        let stopId = row.interjection.id, layerId = row.layer.id
        let key = "\(stopId):\(copy ?? "stream")"
        // Once a launch for each stop and copy: a quote that wasn't heard isn't fetched again at every tap.
        guard !StopHearingGate.tried.contains(key) else { return }
        StopHearingGate.listening?.cancel() // one listen at a time: they share the window cache, and only the newest matters
        StopHearingGate.listening = Task { @MainActor [weak self] in
            guard let self, let store = try? requireStore() else { return }
            var audioURL = localURL
            if audioURL == nil {
                // Low Data Mode or no network: nothing is fetched, and it isn't counted as a try.
                guard await QuoteLinkNetwork.current() != .constrained else { return }
                audioURL = try? await StoreReader(store).read(priority: .utility) { store in
                    try store.loadItem(id: itemId).media?.url.flatMap(URL.init(string:))
                }
            }
            guard let audioURL, !Task.isCancelled else { return }
            // No length: the feed's is shorter than a copy with ads in it, and would cut the search off.
            let result = await QuoteLinkFinder.find(
                quote: request.quote, audioURL: audioURL, itemId: itemId, durationMs: nil,
                estimateMs: request.estimateMs, transcriber: sourceTranscriptionClient)
            guard !Task.isCancelled else { return }
            guard case .found(let heardMs) = result else {
                StopHearingGate.tried.insert(key)
                diagnostics["lastStopHeard"] = "about_here"
                return
            }
            let moved = try? await StoreReader(store).read(priority: .userInitiated) {
                try StopHearing.moveToHeard(
                    startMs: heardMs, copy: copy, stopId: stopId, layerId: layerId, store: $0)
            }
            diagnostics["lastStopHeard"] = moved == true ? "heard" : "not_moved"
            if moved != nil { StopHearingGate.tried.insert(key) } // a failed save is tried again
            guard moved == true else { return }
            // The listener already went to it: playing on across its new time doesn't offer it again.
            sharedMarginOffers.markAnnounced(stopId)
            await refreshMarginRowsAsync()
            if activeItemId == itemId {
                hangTelemetry.labels.scoped("stopHearing.moved") { refreshSelectedItemInBackground() }
            }
        }
    }
}

/// This launch's listening for stops: what was tried, the one running, and whether a landing was the app's own.
@MainActor
enum StopHearingGate {
    static var tried: Set<String> = []
    static var listening: Task<Void, Never>?
    private(set) static var isSuppressed = false

    /// Runs a landing nobody tapped (the queue moving on), which is never listened for.
    static func withoutHearing(_ land: () -> Void) {
        isSuppressed = true
        defer { isSuppressed = false }
        land()
    }
}
